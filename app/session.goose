// ROM and BIOS transitions, save media, and save states.
var front_loaded: bool = false;
// The BIOS actually running, independent of the selection for the next boot.
var front_bios_kind:          i64     = 0;
var front_bios_eeprom_loaded: bool    = false;
var front_bios_start:         i64     = 0;
var front_path:               u8[>..] = [];
var front_label:              u8[>..] = [];

extern fn host_absolute_path(path: const u8[:], out: u8[:]) -> i64;
extern fn host_file_mtime(path: const u8[:], out: u8[:]) -> i64;

fn front_basename(path: const u8[:]) -> const u8[:] {
    var start: i64 = 0;
    for i in path.len { if path[i] == '/' || path[i] == 92 { start = i + 1; } }
    return path[start..];
}

fn front_save_media() -> bool {
    if !front_loaded { return true; }
    // ROM switch, reset and exit all pass through here: remember the
    // last frame for the Recent ROMs list before the machine changes.
    front_capture_thumbnail();
    if front_path.len > 0 && !save_saves(front_path) { front_notify("Could not write cartridge save data"); return false; }
    if front_bios_kind > 0 && !save_bios_eeprom(front_bios_kind) {
        front_notify("Could not write BIOS internal EEPROM"); return false;
    }
    return true;
}
fn front_bios_path() -> u8[>..] { return bios_path(settings.bios, ".bin"); }

fn read_selected_bios(bios: u8[>..]&) -> bool {
    return read_file(front_bios_path(), bios) && bios.len > 0 && bios.len <= 65536;
}

fn front_boot(image: const u8[:], bios: const u8[:]) -> bool {
    let with_bios = bios.len > 0;
    // Read and validate before replacing the current machine. Missing files
    // retain the normal first-boot defaults; unreadable/corrupt files do not.
    var internal: u8[>..] = [];
    if with_bios && !read_bios_eeprom(settings.bios, internal) {
        front_notify("Could not read BIOS internal EEPROM; current machine preserved"); return false;
    }
    let model = if !with_bios { core::MODEL_AUTO } else if settings.bios == 1 { core::MODEL_MONO } else { core::MODEL_COLOR };
    core::set_model(model);
    if with_bios { core::power_on_with_bios(image, bios); }
    else { core::power_on(image); }
    front_bios_kind = if with_bios { settings.bios } else { 0 };
    front_bios_eeprom_loaded = internal.len > 0;
    if front_bios_eeprom_loaded { core::save_load(core::SAVE_INTERNAL_EEPROM, internal); }
    core::set_audio(true);
    front_fault = false; front_loaded = true; front_bios_start = 0;
    front_ff_toggle = false; front_ff_active = false;
    rewind_clear();
    return true;
}
fn front_load(path: const u8[:]) -> bool { return front_load_rom_offer(path, false, true); }
fn front_load_rom(path: const u8[:], for_link: bool) -> bool { return front_load_rom_offer(path, for_link, !for_link); }
// offer_resume restores saved resume data after booting; Reset and
// Start Fresh pass false so they always boot from the beginning.
fn front_load_rom_offer(path: const u8[:], for_link: bool, offer_resume: bool) -> bool {
    var image: u8[>..] = [];
    if !read_file(path, image) || image.len < 16 || image.len > 16777216 {
        front_notify(str("Cannot open ROM: ", path)); return false;
    }
    var absolute: u8[4096] = [0; 4096];
    let path_len = host_absolute_path(path, absolute[..]);
    let new_path = if path_len > 0 && path_len < 4096 { str(absolute[..path_len]) } else { str(path) };
    // Switching ROMs parks the current session as resume data first.
    // Reopening the same ROM does too, so the automatic restore below
    // lands back on the moment the player reopened from; Reset and
    // Start Fresh pass offer_resume=false and must not save, or the
    // data would keep the moment the player just reset away from.
    // Reopening the ROM already running therefore keeps continuity
    // instead of restarting it.
    let switching = front_path.len > 0 && new_path != front_path[..];
    if !front_save_media() { return false; }
    if (switching || offer_resume) && !for_link { front_save_resume(); }
    var bios: u8[>..] = [];
    if settings.bios != 0 && !read_selected_bios(bios) {
        bios.clear();
        front_notify("Selected BIOS missing or invalid; using direct boot");
    }
    if !front_boot(image[..], bios[..]) { return false; }
    if !for_link && link_in_room() { link_end("Left Swan Revival"); }
    front_path = str(new_path);
    front_label = str(front_basename(path));
    // Existing ROM-local EEPROM remains the fallback until the console has
    // its own save. An older sidecar must not overwrite newly edited BIOS data.
    load_saves(front_path, !front_bios_eeprom_loaded); sync_rtc_to_host();
    // A portrait footer selects the default; explicit orientation remains selectable.
    settings.rotation = if core::is_vertical() { 2 } else { 0 };
    settings_recent(front_path);
    if !for_link && !front_smoke && !front_check { settings_set_last_rom(front_path); }
    settings_save();
    gfx::set_title(str("Gooswan - ", front_label));
    front_resize(); front_resync();
    if offer_resume && !for_link { front_restore_resume(); }
    return true;
}
fn front_reset() {
    if front_path.len > 0 { let path = str(front_path); front_load_rom_offer(path, false, false); return; }
    // Reset boots the BIOS normally (no Start hold), as on real hardware.
    if front_loaded { front_boot_bios(false); }
}
fn front_start_bios() { front_boot_bios(true); }
fn front_boot_bios(open_settings: bool) {
    if settings.bios == 0 { front_notify("Select a BIOS in Settings > ROM first"); return; }
    // Validate before replacing the current game.
    var bios: u8[>..] = [];
    if !read_selected_bios(bios) { front_notify("Selected BIOS is missing or invalid"); return; }
    if !front_save_media() { return; }
    front_save_resume();
    var image: u8[65536] = [0; 65536];
    image[0] = 0xF4; image[65520] = 0xEA; image[65524] = 0x40;
    if !front_boot(image[..], bios[..]) { return; }
    if link_in_room() { link_end("Left Swan Revival"); }
    front_path = [];
    // Ending the session in the BIOS means the next launch should not
    // reopen the previous game.
    if !front_smoke && !front_check { settings_clear_last_rom(); settings_save(); }
    // Like Swanium, hold Start briefly to enter the console settings.
    front_bios_start = if open_settings { 12 } else { 0 };
    front_label = str(if open_settings { "BIOS Settings" } else { "BIOS" });
    gfx::set_title(if open_settings { "Gooswan - BIOS Settings" } else { "Gooswan - BIOS" });
    front_resync();
}
// Ten save-state slots per ROM. Slot 1 keeps the original file name
// (<hash>.state) so states written before slots existed stay readable;
// slots 2-10 are <hash>.<slot>.state beside it under states/.
let FRONT_STATE_SLOTS: i64 = 10;
fn front_state_path(slot: i64 = 1) -> u8[>..] {
    // Full-path identity prevents same-name ROMs in different folders colliding.
    if slot <= 1 { return config_path(str("states/", hash(front_path[..]), ".state")); }
    return config_path(str("states/", hash(front_path[..]), ".", slot, ".state"));
}
fn front_state_exists(slot: i64) -> bool {
    return front_path.len > 0 && file_exists(front_state_path(slot));
}
// "YYYY-MM-DD HH:MM" in local time, or empty when the slot has no file
// or its modification time cannot be read.
fn front_state_date(slot: i64) -> u8[>..] {
    if front_path.len == 0 { return []; }
    var buffer: u8[32] = [0; 32];
    let length = host_file_mtime(front_state_path(slot), buffer[..]);
    if length <= 0 || length >= 32 { return []; }
    return str(buffer[..length]);
}
fn front_save_state(slot: i64 = 1) {
    if link_active() { front_notify("Leave the room before saving a state"); return; }
    if !front_loaded || front_path.len == 0 { front_notify("Open a cartridge ROM first"); return; }
    if slot < 1 || slot > FRONT_STATE_SLOTS { front_notify("Invalid save state slot"); return; }
    if !app_mkdirs(config_path("states")) || !write_file_atomic(front_state_path(slot), core::save_state_bytes()) {
        front_notify("Could not write save state"); return;
    }
    front_notify(str("State saved to slot ", slot));
}
fn front_load_state(slot: i64 = 1) {
    if link_active() { front_notify("Leave the room before loading a state"); return; }
    if !front_loaded || front_path.len == 0 { front_notify("Open a cartridge ROM first"); return; }
    if slot < 1 || slot > FRONT_STATE_SLOTS { front_notify("Invalid save state slot"); return; }
    var data: u8[>..] = [];
    if !read_file(front_state_path(slot), data) { front_notify(str("No readable save state in slot ", slot)); return; }
    if !core::load_state_bytes(data) { front_notify("Invalid, damaged or incompatible save state"); return; }
    front_fault = false; front_bios_start = 0; rewind_clear(); front_resync(); front_notify(str("State loaded from slot ", slot));
}

// Resume data: one automatic save state per ROM under states/, beside
// the manual slots, written on exit and on switching away from a ROM
// and restored without asking when the ROM opens again, like an
// autosave. Reset boots from the beginning; Emu > Start Fresh also
// deletes the file so the next launch starts fresh too.
fn front_resume_path() -> u8[>..] {
    return config_path(str("states/", hash(front_path[..]), ".resume.state"));
}
fn front_resume_exists() -> bool {
    return front_path.len > 0 && settings_dir.len > 0 && file_exists(front_resume_path());
}
fn front_save_resume() -> bool {
    if !settings.resume { return true; }
    if !front_loaded || front_path.len == 0 || front_fault { return true; }
    if link_active() || front_check || front_smoke { return true; }
    if settings_dir.len == 0 { return false; }
    let data = core::save_state_bytes();
    if data.len == 0 { return false; }
    return app_mkdirs(config_path("states")) && write_file_atomic(front_resume_path(), data);
}
fn front_restore_resume() {
    if !settings.resume || link_active() || front_check || front_smoke { return; }
    if !front_resume_exists() { return; }
    var data: u8[>..] = [];
    if !read_file(front_resume_path(), data) || !core::load_state_bytes(data) {
        // Damaged or incompatible data must not block a fresh start;
        // drop it so it does not fail again on every launch.
        delete_file(front_resume_path());
        front_notify("Resume data was damaged or incompatible; starting fresh");
        rewind_clear(); front_resync();
        return;
    }
    front_fault = false; front_bios_start = 0; rewind_clear(); front_resync();
    front_notify("Resumed where you left off");
}
fn front_start_fresh() {
    if link_active() { front_notify("Leave the room before starting fresh"); return; }
    if front_path.len == 0 { front_notify("Open a cartridge ROM first"); return; }
    delete_file(front_resume_path());
    let path = str(front_path);
    front_load_rom_offer(path, false, false);
}
// Launching the app reopens the ROM the last session ended in, and
// front_load restores its resume data, so the app starts where it was
// quit. A ROM named on the command line takes priority and never
// reaches here. A missing file (moved ROM, unmounted drive) keeps the
// record and falls back to the welcome screen; a file that exists but
// cannot load is dropped from the record so it does not fail on every
// launch.
fn front_open_last_rom() -> bool {
    if !settings.resume || front_check || front_smoke || front_cancel_live { return false; }
    let path = settings_last_rom();
    if path.len == 0 || !file_exists(path) { return false; }
    if front_load(path) { return true; }
    settings_clear_last_rom(); settings_save();
    return false;
}
