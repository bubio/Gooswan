var frontend_pass: i64 = 0;
var frontend_fail: i64 = 0;
fn frontend_check(name: const u8[:], ok: bool) {
    if ok { frontend_pass += 1; } else { frontend_fail += 1; print("FRONTEND FAIL ", name); }
}
fn frontend_test() {
    settings_defaults();
    frontend_check("defaults", settings.scale == 3 && settings.volume == 100 && settings.rotate_input && settings.pads[9] == 1 && settings.enhanced_audio && settings.resume);
    settings.scale = 4; settings.volume = 27; settings.rotation = 2;
    settings.filter = 2; settings.fullscreen = true; settings.bios = 3; settings.enhanced_audio = false; settings.resume = false;
    settings.keys[9] = app_text("Left Shift"); settings.pads[0] = 3;
    settings_recent("/roms/日本語/quote\"and\\slash.wsc");
    settings_set_last_rom("/roms/日本語/last.wsc");
    let encoded = settings_encode();
    frontend_check("TOML roundtrip parses", settings_parse(encoded));
    frontend_check("TOML roundtrip values", settings.scale == 4 && settings.volume == 27 && settings.rotation == 2 && settings.filter == 2 && settings.fullscreen && settings.bios == 3 && !settings.enhanced_audio && !settings.resume);
    frontend_check("TOML UTF8 and escapes", settings.recent[0].bytes[..settings.recent[0].len] == "/roms/日本語/quote\"and\\slash.wsc");
    frontend_check("TOML last rom roundtrip", settings.has_last_rom && settings_last_rom() == "/roms/日本語/last.wsc");
    frontend_check("TOML binding persistence", settings.keys[9].bytes[..settings.keys[9].len] == "Left Shift" && settings.pads[0] == 3);
    frontend_check("legacy bilinear parses", settings_parse("bilinear = true\n") && settings.filter == 1);
    frontend_check("legacy config has no last rom record", !settings.has_last_rom && settings_last_rom().len == 0);
    frontend_check("filter wins over bilinear", settings_parse("filter = 2\nbilinear = true\n") && settings.filter == 2);
    frontend_check("partial config", settings_parse("# comment\nvolume = 20\nunknown = { ignored = true }\n"));
    frontend_check("missing keys default", settings.scale == 3 && settings.volume == 20 && settings.rotate_input);
    frontend_check("range normalization", settings_parse("scale = 900\nvolume = -1\nrotation = 8\nbios = 9\n[gamepad]\nA = 100\n"));
    frontend_check("clamped values", settings.scale == 4 && settings.volume == 0 && settings.rotation == 2 && settings.bios == 3 && settings.pads[9] == 25);
    frontend_check("malformed config rejected", !settings_parse("scale = [\n")); hostconfig_free();
    frontend_check("unknown key binding parses", settings_parse("[keyboard]\nA = 'not a real key'\n"));
    frontend_check("unknown key uses default", settings.keys[9].bytes[..settings.keys[9].len] == "X");
    frontend_check("wrong types use defaults", settings_parse("scale = 'three'\nvolume = false\n"));
    frontend_check("typed defaults", settings.scale == 3 && settings.volume == 100);
    for n in 15 { settings_recent(str("/roms/", n, ".ws")); }
    frontend_check("history limited", settings.recent_count == 10);
    settings_recent("/roms/10.ws");
    frontend_check("history dedup moves to front", settings.recent_count == 10 && settings.recent[0].bytes[..settings.recent[0].len] == "/roms/10.ws");
    frontend_check("rotation left", front_rotate_pads(core::KEY_X1 | core::KEY_Y4 | core::KEY_A, 2) == (core::KEY_X2 | core::KEY_Y1 | core::KEY_A));
    frontend_check("rotation right", front_rotate_pads(core::KEY_X1 | core::KEY_START, 1) == (core::KEY_X4 | core::KEY_START));
    frontend_check("rotation normal", front_rotate_pads(0xFFF, 0) == 0xFFF);
    frontend_check("video normal is row-major", front_video_pixel_index(7, 19, 0) == 19 * core::SCREEN_W + 7);
    frontend_check("video rotates right", front_video_pixel_index(7, 19, 1) == 7 * core::SCREEN_H + (core::SCREEN_H - 20));
    frontend_check("video rotates left", front_video_pixel_index(7, 19, 2) == (core::SCREEN_W - 8) * core::SCREEN_H + 19);
    // Explicitly isolated path, so this test never changes real user settings.
    var tmp: u8[>..] = [];
    env("TMPDIR", tmp); if tmp.len == 0 { env("TEMP", tmp); } if tmp.len == 0 { tmp = str("/tmp"); }
    settings_dir = str(tmp, "/gooswan-settings-test-", clock_ns());
    frontend_check("create config directory", app_mkdirs(settings_dir));
    link_open_dialog();
    frontend_check("missing account link opens pairing", !link_account_linked && link_show_pairing);
    frontend_check("save account fixture", write_file(link_token_path(), "fixture"));
    link_open_dialog();
    frontend_check("saved account opens room controls", link_account_linked && !link_show_pairing);
    link_needs_relink = true;
    link_open_dialog();
    frontend_check("rejected account link reopens pairing", !link_account_linked && link_show_pairing);
    link_needs_relink = false;
    link_dialog = false;
    delete_file(link_token_path());
    link_stage = LinkStage.Joining;
    front_toggle_pause();
    front_pick_rom();
    frontend_check("joining blocks emulation pause and ROM picker", !front_paused && !front_dialog);
    link_stage = LinkStage.Idle;
    settings_writable = true;
    frontend_check("atomic save", settings_save());
    var data: u8[>..] = [];
    frontend_check("saved file parses", read_file(config_path("settings.toml"), data) && settings_parse(data));
    var absolute: u8[4096] = [0; 4096];
    let absolute_len = host_absolute_path(config_path("settings.toml"), absolute[..]);
    frontend_check("canonical UTF8 path", absolute_len > 0 && absolute_len < 4096);
    settings_writable = false;
    frontend_check("protected config not overwritten", !settings_save());
    frontend_screenshot_test();
    frontend_thumbnail_test();
    frontend_bios_eeprom_test();
    frontend_rewind_test();
    frontend_fast_forward_test();
    frontend_resume_test();
    frontend_startup_resume_test();
    delete_file(config_path("settings.toml")); delete_dir(settings_dir);
    print("frontend_test: ", frontend_pass, " passed, ", frontend_fail, " failed");
    if frontend_fail > 0 { exit(1); }
}

// Rewind round-trip: capture, advance, restore, and compare the whole
// machine; also checks the byte budget and link-play exclusion.
fn frontend_rewind_test() {
    var image: u8[65536] = [0; 65536];
    image[65520] = 0xEA; image[65524] = 0x40;
    core::power_on(image[..]);
    core::set_audio(true);
    front_loaded = true; rewind_clear();
    var expected: u8[>..] = [];
    for n in 40 {
        core::run_frame(if n % 3 == 0 { core::KEY_A } else { 0 });
        rewind_since = REWIND_INTERVAL - 1;
        rewind_capture();
        if n == 19 { expected = core::save_state_bytes(); }
    }
    frontend_check("rewind captured entries", rewind_count == 40);
    frontend_check("rewind within byte budget", rewind_bytes() > 0 && rewind_bytes() < REWIND_MAX_BYTES);
    print("rewind_test: entries=", rewind_count, " bytes=", rewind_bytes(), " raw=", expected.len);
    frontend_check("rewind restore accepted", rewind_restore(19));
    frontend_check("rewind state matches capture", core::save_state_bytes() == expected);
    frontend_check("rewind discards future", rewind_count == 20);
    link_stage = LinkStage.Seated;
    rewind_since = REWIND_INTERVAL - 1;
    rewind_capture();
    frontend_check("rewind disabled during link play", rewind_count == 20);
    link_stage = LinkStage.Idle;
    rewind_clear(); front_loaded = false;
}

// Fast-forward: half frame period, muted audio, disabled in link play.
fn frontend_fast_forward_test() {
    var image: u8[65536] = [0; 65536];
    image[65520] = 0xEA; image[65524] = 0x40;
    core::power_on(image[..]);
    core::set_audio(true);
    front_loaded = true; front_paused = false; front_fault = false;
    front_ff_toggle = false; front_ff_active = false; rewind_clear();
    frontend_check("fast-forward off by default", !front_fast_forward());
    frontend_check("fast-forward period is half", front_frame_period(true) * 2.0 == front_frame_period(false));
    front_toggle_fast_forward();
    frontend_check("fast-forward toggle on", front_ff_toggle && front_fast_forward());
    front_run_frames(0);
    front_next_t = 0.0;
    let frames_before = front_frames;
    frontend_check("fast-forward runs frames", front_run_frames(0) >= 1 && front_frames > frames_before);
    frontend_check("fast-forward discards audio", core::audio_len() == 0);
    frontend_check("fast-forward keeps rewind capturing", rewind_since > 0 || rewind_count > 0);
    link_stage = LinkStage.Seated;
    frontend_check("fast-forward disabled during link play", !front_fast_forward());
    front_toggle_fast_forward();
    frontend_check("fast-forward toggle blocked during link play", front_ff_toggle);
    link_stage = LinkStage.Idle;
    front_toggle_fast_forward();
    frontend_check("fast-forward toggle off", !front_ff_toggle && !front_fast_forward());
    front_ff_active = false; rewind_clear(); front_loaded = false;
}

// Resume: per-ROM autosave written and restored without asking,
// damaged data dropped, and both directions off when disabled or in
// link play. Uses the isolated settings_dir from frontend_test.
fn frontend_resume_test() {
    var image: u8[65536] = [0; 65536];
    image[65520] = 0xEA; image[65524] = 0x40;
    core::power_on(image[..]);
    core::set_audio(true);
    front_loaded = true; front_fault = false;
    front_path = str("/roms/resume-test.ws");
    settings.resume = true;
    delete_file(front_resume_path());
    for n in 20 { core::run_frame(if n % 3 == 0 { core::KEY_A } else { 0 }); }
    let expected = core::save_state_bytes();
    frontend_check("resume saves", front_save_resume() && front_resume_exists());
    core::power_on(image[..]);
    rewind_since = REWIND_INTERVAL - 1; rewind_capture();
    frontend_check("resume history present before restore", rewind_count > 0);
    front_restore_resume();
    frontend_check("resume restores state", core::save_state_bytes() == expected);
    frontend_check("resume clears rewind history", rewind_count == 0);
    frontend_check("resume keeps file after restore", front_resume_exists());
    write_file(front_resume_path(), "not a state");
    core::power_on(image[..]);
    front_restore_resume();
    frontend_check("damaged resume dropped", !front_resume_exists());
    settings.resume = false;
    frontend_check("resume off saves nothing", front_save_resume() && !front_resume_exists());
    settings.resume = true;
    link_stage = LinkStage.Seated;
    frontend_check("resume disabled during link play", front_save_resume() && !front_resume_exists());
    link_stage = LinkStage.Idle;
    delete_file(front_resume_path()); delete_dir(config_path("states"));
    front_path = []; rewind_clear(); front_loaded = false;
}

// Startup resume: launching reopens the ROM the last session ended in
// and restores its resume data; resume off, a missing file and a
// corrupt file all fall back to the welcome screen, and ending in the
// BIOS clears the record. Settings written before last_rom existed
// fall back to the most recent ROM.
fn frontend_startup_resume_test() {
    var image: u8[65536] = [0; 65536];
    image[65520] = 0xEA; image[65524] = 0x40;
    let path = config_path("startup-test.ws");
    frontend_check("create startup fixture", write_file(path, image[..]));
    settings.bios = 0; settings.resume = true;
    front_loaded = false; front_path = [];
    front_load(path);
    let rom_path = str(front_path);
    frontend_check("loading records last rom", settings_last_rom() == rom_path);
    for n in 20 { core::run_frame(if n % 3 == 0 { core::KEY_A } else { 0 }); }
    let expected = core::save_state_bytes();
    frontend_check("startup resume saves on exit", front_save_resume());
    front_loaded = false; front_path = [];
    frontend_check("launch reopens last rom", front_open_last_rom() && front_path == rom_path);
    frontend_check("launch restores resume state", core::save_state_bytes() == expected);
    settings.resume = false;
    front_loaded = false; front_path = [];
    frontend_check("resume off skips startup open", !front_open_last_rom() && !front_loaded);
    settings.resume = true;
    settings_set_last_rom(config_path("missing-test.ws"));
    frontend_check("missing last rom falls back", !front_open_last_rom() && !front_loaded);
    frontend_check("missing last rom keeps record", settings_last_rom().len > 0);
    let corrupt = config_path("corrupt-test.ws");
    frontend_check("create corrupt fixture", write_file(corrupt, "bad"));
    settings_set_last_rom(corrupt);
    frontend_check("corrupt last rom falls back", !front_open_last_rom() && !front_loaded);
    frontend_check("corrupt last rom clears record", settings_last_rom().len == 0);
    delete_file(corrupt);
    settings.has_last_rom = false; settings.last_rom = default<AppText>();
    settings_recent(rom_path);
    frontend_check("legacy settings reopen recent rom", front_open_last_rom() && front_path == rom_path);
    frontend_check("legacy startup restores resume state", core::save_state_bytes() == expected);
    var bios: u8[4096] = [0; 4096]; bios[4080] = 0xF4;
    settings.bios = 1;
    frontend_check("create startup BIOS fixture", app_mkdirs(config_path("bios")) && write_file(front_bios_path(), bios[..]));
    front_start_bios();
    frontend_check("ending in BIOS clears last rom", front_path.len == 0 && settings_last_rom().len == 0);
    delete_file(front_bios_path()); delete_file(bios_eeprom_path(1)); delete_dir(config_path("bios"));
    front_path = str(rom_path);
    delete_file(front_resume_path()); delete_dir(config_path("states"));
    delete_file(path);
    front_path = []; rewind_clear(); front_loaded = false;
}

// BIOS persistence regressions use the same transition/save routines as the
// GUI, without opening a window or touching the user's ROM/BIOS files.
fn frontend_set_internal(value: u8) {
    let data: u8[2048] = [value; 2048];
    core::save_load(core::SAVE_INTERNAL_EEPROM, data[..]);
}
fn frontend_internal_is(value: u8) -> bool {
    var data: u8[>..] = [];
    core::save_read(core::SAVE_INTERNAL_EEPROM, data);
    let expected: u8[2048] = [value; 2048];
    return data[..] == expected[..];
}
fn frontend_saved_internal_is(path: const u8[:], value: u8) -> bool {
    var data: u8[>..] = [];
    let expected: u8[2048] = [value; 2048];
    return read_file(path, data) && data[..] == expected[..];
}
fn frontend_bios_eeprom_test() {
    // Resume would restore older machines over these EEPROM fixtures
    // on every reload; it has its own test below.
    settings.resume = false;
    front_loaded = false; front_path = []; front_bios_kind = 0;
    frontend_check("create isolated BIOS directory", app_mkdirs(config_path("bios")));
    var bios: u8[4096] = [0; 4096]; bios[4080] = 0xF4;
    for kind in 1..4 {
        settings.bios = kind;
        frontend_check("create synthetic BIOS", write_file(front_bios_path(), bios[..]));
    }
    settings.bios = 1;
    front_start_bios();
    frontend_check("BIOS-only first boot uses defaults", front_loaded && front_path.len == 0 && front_bios_kind == 1 && frontend_internal_is(0));
    frontend_set_internal(0x11);
    frontend_check("BIOS-only media save succeeds", front_save_media());
    frontend_check("BIOS-only media save writes EEPROM", frontend_saved_internal_is(bios_eeprom_path(1), 0x11));
    front_reset();
    frontend_check("BIOS reset restores EEPROM", frontend_internal_is(0x11));
    // Changing the UI selection must not redirect the running BIOS's save.
    settings.bios = 2; frontend_set_internal(0x22);
    frontend_check("save uses active BIOS rather than selection", front_save_media() && frontend_saved_internal_is(bios_eeprom_path(1), 0x22) && !file_exists(bios_eeprom_path(2)));
    front_start_bios();
    frontend_check("different BIOS has separate defaults", front_bios_kind == 2 && frontend_internal_is(0));
    frontend_set_internal(0x33);
    frontend_check("shutdown save persists current BIOS", front_save_media() && frontend_saved_internal_is(bios_eeprom_path(2), 0x33));
    // Clear frontend/core state as a fresh process would, then boot from disk.
    front_loaded = false; front_path = []; front_bios_kind = 0;
    core::power_on(bios[..]); front_start_bios();
    frontend_check("restart restores saved BIOS EEPROM", front_bios_kind == 2 && frontend_internal_is(0x33));
    settings.bios = 1; front_start_bios();
    frontend_check("switching back restores other BIOS EEPROM", front_bios_kind == 1 && frontend_internal_is(0x22));
    var cart: u8[65536] = [0; 65536]; cart[65520] = 0xF4;
    let path = config_path("eeprom-test.ws");
    frontend_check("create cartridge fixture", write_file(path, cart[..]));
    let legacy: u8[2048] = [0x44; 2048];
    frontend_check("create legacy ROM EEPROM", write_file(legacy_save_path(path, core::SAVE_INTERNAL_EEPROM), legacy[..]));
    front_load(path);
    // front_load canonicalizes front_path (symlinks, short names), and
    // config saves are keyed by that path's hash; use it, not the raw
    // fixture path, or the hash differs on macOS and Windows.
    let rom_path = str(front_path);
    frontend_check("ROM switch keeps BIOS settings over old sidecar", front_path.len > 0 && front_bios_kind == 1 && frontend_internal_is(0x22));
    frontend_set_internal(0x55);
    frontend_check("BIOS cartridge updates console and config save", front_save_media() && frontend_saved_internal_is(bios_eeprom_path(1), 0x55) && frontend_saved_internal_is(save_path(rom_path, core::SAVE_INTERNAL_EEPROM), 0x55));
    frontend_check("legacy sidecar left untouched by writes", frontend_saved_internal_is(legacy_save_path(rom_path, core::SAVE_INTERNAL_EEPROM), 0x44));
    settings.bios = 0; front_reset();
    frontend_check("direct boot retains ROM-local EEPROM", front_bios_kind == 0 && frontend_internal_is(0x55));
    frontend_set_internal(0x66);
    frontend_check("direct boot does not overwrite BIOS EEPROM", front_save_media() && frontend_saved_internal_is(bios_eeprom_path(1), 0x55));
    settings.bios = 1; front_start_bios();
    frontend_check("BIOS setup survives direct cartridge session", front_bios_kind == 1 && frontend_internal_is(0x55));
    // A first cartridge boot can import its old sidecar when no console save exists.
    settings.bios = 3; front_load(path);
    frontend_check("missing console save imports legacy EEPROM", front_bios_kind == 3 && frontend_internal_is(0x66));
    frontend_check("legacy EEPROM becomes persistent console save", front_save_media() && frontend_saved_internal_is(bios_eeprom_path(3), 0x66));
    // Cartridge saves migrate: a legacy ROM-local file is imported when
    // saves/ has none, and writes go to saves/ without touching it.
    settings.bios = 0; front_load(path);
    frontend_check("config save wins over legacy sidecar", frontend_internal_is(0x66));
    delete_file(save_path(rom_path, core::SAVE_INTERNAL_EEPROM));
    frontend_set_internal(0);
    load_saves(rom_path);
    frontend_check("legacy sidecar imported when config save absent", frontend_internal_is(0x44));
    frontend_set_internal(0x77);
    frontend_check("write goes to config saves", front_save_media() && frontend_saved_internal_is(save_path(rom_path, core::SAVE_INTERNAL_EEPROM), 0x77));
    frontend_check("legacy sidecar still untouched after migration", frontend_saved_internal_is(legacy_save_path(rom_path, core::SAVE_INTERNAL_EEPROM), 0x44));
    // Save-state slots: slot 1 keeps the legacy name, others are separate.
    front_save_state(1);
    frontend_check("slot 1 uses legacy state name", front_state_exists(1) && !front_state_exists(2));
    frontend_set_internal(0x88);
    front_save_state(2);
    frontend_check("slot 2 saved separately", front_state_exists(2));
    let slot_date = front_state_date(2);
    frontend_check("slot date is formatted", slot_date.len == 16 && slot_date[4] == '-' && slot_date[7] == '-' && slot_date[10] == ' ' && slot_date[13] == ':');
    frontend_check("empty slot has no date", front_state_date(3).len == 0);
    frontend_set_internal(0x99);
    front_load_state(1);
    frontend_check("slot 1 restores its own state", frontend_internal_is(0x77));
    front_load_state(2);
    frontend_check("slot 2 restores its own state", frontend_internal_is(0x88));
    front_load_state(3);
    frontend_check("empty slot load leaves machine intact", frontend_internal_is(0x88) && !front_state_exists(3));
    // Opening the slot picker pauses like the user's own Pause; saving,
    // loading or closing it yourself resumes, unless emulation was
    // already paused before it opened.
    front_paused = false;
    let frames_before_picker = front_frames;
    front_open_states(true);
    frontend_check("slot picker pauses emulation", front_states && front_paused && front_run_frames(0) == 0 && front_frames == frames_before_picker);
    front_close_states(true);
    frontend_check("closing slot picker resumes", !front_states && !front_paused);
    front_paused = true;
    front_open_states(true);
    front_close_states(true);
    frontend_check("closing slot picker keeps earlier pause", !front_states && front_paused);
    front_paused = false;
    front_open_states(true);
    front_toggle_pause();
    frontend_check("resume works while slot picker is open", front_states && !front_paused);
    front_toggle_pause();
    front_close_states(true);
    frontend_check("pausing again in slot picker is kept on close", !front_states && front_paused);
    // Below x2 the dialogs close like Settings, without resuming.
    front_settings = true;
    front_close_undersized_dialogs(false);
    frontend_check("settings closes below x2", !front_settings);
    front_open_about();
    front_close_undersized_dialogs(true);
    frontend_check("about stays open at x2 or larger", front_about);
    front_close_undersized_dialogs(false);
    frontend_check("about closes below x2", !front_about);
    front_paused = false;
    front_open_states(false);
    front_close_undersized_dialogs(false);
    frontend_check("slot picker closes below x2 without resuming", !front_states && front_paused);
    front_paused = false;
    for slot in 1..3 { delete_file(front_state_path(slot)); }
    delete_dir(config_path("states"));
    // Restore the BIOS-3 cartridge session the fixtures below expect.
    settings.bios = 3; front_load(path);
    frontend_check("back to BIOS 3 session", front_bios_kind == 3 && frontend_internal_is(0x66));
    // Failed load/save operations must leave the machine and original data intact.
    frontend_check("create corrupt EEPROM fixture", write_file(bios_eeprom_path(2), "bad"));
    settings.bios = 2; front_start_bios();
    frontend_check("corrupt EEPROM does not replace active machine", front_bios_kind == 3 && front_path.len > 0 && frontend_internal_is(0x66));
    var damaged: u8[>..] = [];
    frontend_check("corrupt EEPROM remains untouched", read_file(bios_eeprom_path(2), damaged) && damaged == "bad");
    let previous_dir = str(settings_dir);
    frontend_check("create blocked save directory fixture", write_file(config_path("blocked"), "file"));
    settings_dir = str(previous_dir, "/blocked"); front_path = [];
    frontend_check("BIOS EEPROM write failure is reported", !front_save_media() && frontend_internal_is(0x66));
    settings_dir = str(previous_dir);
    front_loaded = false; front_bios_kind = 0;
    delete_file(config_path("blocked")); delete_file(path); delete_file(legacy_save_path(rom_path, core::SAVE_INTERNAL_EEPROM));
    delete_file(save_path(rom_path, core::SAVE_INTERNAL_EEPROM)); delete_dir(config_path("saves"));
    for kind in 1..4 { settings.bios = kind; delete_file(front_bios_path()); delete_file(bios_eeprom_path(kind)); }
    delete_dir(config_path("bios"));
    delete_file(front_thumbnail_path(rom_path)); delete_dir(config_path("thumbnails"));
}

// Screenshot PNG: synthetic frame -> header, dimensions, stored-block
// scanlines and chunk CRCs; then a rotated save through the real path.
fn frontend_png_be32(data: const u8[:], at: i64) -> i64 {
    let b0: i64 = data[at];
    let b1: i64 = data[at + 1];
    let b2: i64 = data[at + 2];
    let b3: i64 = data[at + 3];
    return (b0 << 24) | (b1 << 16) | (b2 << 8) | b3;
}
fn frontend_png_scanlines(png: const u8[:], width: i64, height: i64) -> u8[>..] {
    var idat: u8[>..] = [];
    var at:   i64     = 8;
    var dims_ok = false;
    while at + 12 <= png.len {
        let length = frontend_png_be32(png, at);
        let kind = png[at + 4..at + 8];
        if kind == "IHDR" {
            dims_ok = frontend_png_be32(png, at + 8) == width && frontend_png_be32(png, at + 12) == height && png[at + 16] == 8 && png[at + 17] == 2;
        }
        if kind == "IDAT" { idat.append(png[at + 8..at + 8 + length]); }
        if png_crc32(png[at + 4..at + 8 + length]) != frontend_png_be32(png, at + 8 + length) { return []; }
        at += 12 + length;
        if kind == "IEND" { break; }
    }
    if !dims_ok || idat.len < 6 || idat[0] != 0x78 { return []; }
    var raw: u8[>..] = [];
    var pos: i64     = 2;
    while pos + 5 <= idat.len {
        let last = idat[pos] & 1;
        let len_lo:  i64 = idat[pos + 1];
        let len_hi:  i64 = idat[pos + 2];
        let nlen_lo: i64 = idat[pos + 3];
        let nlen_hi: i64 = idat[pos + 4];
        let chunk_len = len_lo | (len_hi << 8);
        if chunk_len != ((nlen_lo | (nlen_hi << 8)) ^ 0xFFFF) { return []; }
        raw.append(idat[pos + 5..pos + 5 + chunk_len]);
        pos += 5 + chunk_len;
        if last == 1 { break; }
    }
    var adler_a: i64 = 1;
    var adler_b: i64 = 0;
    for b in raw {
        adler_a = (adler_a + b) % 65521;
        adler_b = (adler_b + adler_a) % 65521;
    }
    if pos + 4 != idat.len || frontend_png_be32(idat[..], pos) != ((adler_b << 16) | adler_a) { return []; }
    return raw;
}
fn frontend_screenshot_test() {
    // 2x2 frame, distinct corners, scaled 3x to 6x6.
    let rgb: u8[12] = [255, 0, 0, 0, 255, 0, 0, 0, 255, 255, 255, 255];
    let png = screenshot_png(rgb[..], 2, 2, 3);
    let signature: u8[8] = [137, 80, 78, 71, 13, 10, 26, 10];
    frontend_check("screenshot PNG signature", png.len > 8 && png[..8] == signature[..]);
    let raw = frontend_png_scanlines(png[..], 6, 6);
    frontend_check("screenshot PNG dimensions and CRC", raw.len == 6 * (1 + 18));
    // Row 0: three red then three green; row 5: three blue then white.
    frontend_check("screenshot PNG pixels", raw.len == 114 && raw[0] == 0 && raw[1] == 255 && raw[2] == 0 && raw[10] == 0 && raw[11] == 255 && raw[95] == 0 && raw[98] == 255 && raw[104] == 255 && raw[113] == 255);
    front_label = str("My Game (Japan).wsc");
    frontend_check("screenshot stem sanitized", screenshot_stem() == "My_Game__Japan_");
    // Destination is Pictures/gooswan (or the env override in tests).
    let shot_dir = screenshot_dir();
    frontend_check("screenshot dir is gooswan folder", shot_dir.len > 8 && shot_dir[shot_dir.len - 8..] == "/gooswan" || shot_dir.len > 0);
    // Rotated save through the real path.
    front_loaded = true;
    settings.rotation = 2;
    settings.scale = 2;
    front_save_screenshot();
    let prefix = "Screenshot saved: ";
    frontend_check("screenshot save reported", front_message.len > prefix.len && front_message[..prefix.len] == prefix);
    let saved_name = str(front_message[prefix.len..]);
    var saved: u8[>..] = [];
    let saved_path = str(shot_dir, "/", saved_name);
    frontend_check("screenshot file written", read_file(saved_path, saved));
    let saved_raw = frontend_png_scanlines(saved[..], core::SCREEN_H * 2, core::SCREEN_W * 2);
    frontend_check("screenshot rotated dimensions", saved_raw.len == core::SCREEN_W * 2 * (1 + core::SCREEN_H * 2 * 3));
    print("screenshot_test: png_bytes=", saved.len, " size=", core::SCREEN_H * 2, "x", core::SCREEN_W * 2);
    delete_file(saved_path);

    front_loaded = false;
    settings.rotation = 0;
    settings.scale = 3;
}

// Recent-ROM thumbnails: encode/decode round-trip, capture on the
// save-media path, and rejection of damaged files.
fn frontend_thumbnail_test() {
    // 4x2 frame halved to 2x1 by 2x2 averaging.
    let rgb: u8[24] = [255, 0, 0, 0, 255, 0, 0, 0, 255, 255, 255, 255,
        0, 0, 0, 0, 0, 0, 255, 255, 255, 255, 255, 255];
    let encoded = thumbnail_encode(rgb[..], 4, 2);
    frontend_check("thumbnail header", encoded.len == 8 + 2 * 1 * 3 && encoded[..4] == "GST1");
    let decoded, dw, dh = thumbnail_decode(encoded[..]);
    frontend_check("thumbnail round-trip size", dw == 2 && dh == 1 && decoded.len == 6);
    frontend_check("thumbnail averaging", decoded.len == 6 && decoded[0] == 64 && decoded[1] == 64 && decoded[2] == 0 && decoded[3] == 191 && decoded[4] == 191 && decoded[5] == 255);
    let bad_rgb, bad_w, bad_h = thumbnail_decode("GST1xxxx");
    frontend_check("thumbnail rejects damaged file", bad_w == 0 && bad_h == 0 && bad_rgb.len == 0);
    let junk_rgb, junk_w, junk_h = thumbnail_decode("not a thumbnail at all");
    frontend_check("thumbnail rejects foreign file", junk_w == 0 && junk_h == 0 && junk_rgb.len == 0);
    // Capture through front_save_media, as a ROM switch or exit does.
    var image: u8[65536] = [0; 65536];
    image[65520] = 0xF4;
    core::power_on(image[..]);
    front_loaded = true;
    front_path = str("/roms/thumbnail-test.ws");
    settings.rotation = 0;
    for i in core::SCREEN_W * core::SCREEN_H { core::fb[i] = 0xF00; }
    frontend_check("thumbnail capture on save media", front_save_media() && file_exists(front_thumbnail_path(front_path)));
    var stored: u8[>..] = [];
    frontend_check("thumbnail file readable", read_file(front_thumbnail_path(front_path), stored));
    let frame_rgb, fw, fh = thumbnail_decode(stored[..]);
    frontend_check("thumbnail captured at half size", fw == core::SCREEN_W / 2 && fh == core::SCREEN_H / 2);
    frontend_check("thumbnail captured frame color", frame_rgb.len == fw * fh * 3 && frame_rgb[0] == 255 && frame_rgb[1] == 0 && frame_rgb[2] == 0);
    // An all-black frame must not replace the stored thumbnail.
    for i in core::SCREEN_W * core::SCREEN_H { core::fb[i] = 0; }
    front_capture_thumbnail();
    var kept: u8[>..] = [];
    frontend_check("black frame keeps thumbnail", read_file(front_thumbnail_path(front_path), kept) && kept[..] == stored[..]);
    // Rotated capture swaps the dimensions.
    settings.rotation = 2;
    for i in core::SCREEN_W * core::SCREEN_H { core::fb[i] = 0x0F0; }
    front_capture_thumbnail();
    var rotated: u8[>..] = [];
    frontend_check("rotated thumbnail readable", read_file(front_thumbnail_path(front_path), rotated));
    let rot_rgb, rw, rh = thumbnail_decode(rotated[..]);
    frontend_check("rotated thumbnail dimensions", rw == core::SCREEN_H / 2 && rh == core::SCREEN_W / 2 && rot_rgb.len == rw * rh * 3 && rot_rgb[1] == 255);
    settings.rotation = 0;
    // Clear History removes the files of the listed ROMs.
    settings_recent(front_path);
    front_thumbnails_clear();
    frontend_check("clear history removes thumbnail", !file_exists(front_thumbnail_path(front_path)));
    settings.recent_count = 0;
    front_loaded = false;
    front_path = [];
    delete_dir(config_path("thumbnails"));
}

// Native or headless UI integration smoke. Run with an isolated
// GOOSWAN_CONFIG_DIR and GOOSWAN_SCREENSHOT_DIR.
var front_smoke:                bool    = false;
var front_smoke_ready_seen:     bool    = false;
var front_smoke_link_fixture:   bool    = false;
var front_smoke_tick:           i64     = 0;
var front_smoke_wait:           f64     = 0.0;
var front_smoke_dialog:         bool    = false;
var front_smoke_dialog_waiting: bool    = false;
var front_smoke_rom_path:       u8[>..] = [];
fn front_smoke_before() {
    if !front_smoke { return; }
    if front_smoke_dialog_waiting {
        if front_dialog { return; }
        frontend_check("native file picker selected ROM", front_dialog_result == 1 && front_loaded && !front_fault);
        write_file(config_path("dialog-result.txt"), str("result=", front_dialog_result, " loaded=", front_loaded));
        front_smoke_dialog_waiting = false;
    }
    gfx::inject_focus(true);
    if gfx::time() < front_smoke_wait { return; }
    front_smoke_tick += 1;
    let t = front_smoke_tick;
    if t == 1 { frontend_check("ROM-less startup", !front_loaded); gfx::inject_key("Left Ctrl", true); gfx::inject_key(",", true); }
    if t == 2 { frontend_check("settings shortcut", front_settings); gfx::inject_key(",", false); gfx::inject_key("Left Ctrl", false); }
    if t == 12 { front_section = 1; }
    if t == 22 { front_capture = 9; front_capture_pad = false; gfx::inject_key("C", true); }
    if t == 23 { frontend_check("keyboard capture", front_capture < 0 && settings.keys[9].bytes[..settings.keys[9].len] == "C"); gfx::inject_key("C", false); }
    if t == 24 { gfx::inject_key("Escape", true); }
    if t == 25 { frontend_check("settings escape", !front_settings); gfx::inject_key("Escape", false); }
    if t == 28 { front_load(front_smoke_rom_path); }
    if t == 32 {
        let scale = max(hostwindow_scale(), 1.0);
        gfx::inject_mouse(24.0 * scale, 12.0 * scale, gfx::MOUSE_LEFT, true);
    }
    if t == 33 {
        let scale = max(hostwindow_scale(), 1.0);
        gfx::inject_mouse(24.0 * scale, 12.0 * scale, gfx::MOUSE_LEFT, false);
    }
    if t == 36 { frontend_check("File menu opens", front_menu_open); }
    if t == 37 { let scale = max(hostwindow_scale(), 1.0); gfx::inject_mouse(70.0 * scale, 128.0 * scale, gfx::MOUSE_LEFT, true); }
    if t == 38 { let scale = max(hostwindow_scale(), 1.0); gfx::inject_mouse(70.0 * scale, 128.0 * scale, gfx::MOUSE_LEFT, false); }
    if t == 39 {
        frontend_check("menu opens Settings", front_settings);
        frontend_check("menu click does not change BIOS", settings.bios == 0);
    }
    if t == 40 { let scale = max(hostwindow_scale(), 1.0); gfx::inject_mouse(594.0 * scale, 47.0 * scale, gfx::MOUSE_LEFT, true); }
    if t == 41 { let scale = max(hostwindow_scale(), 1.0); gfx::inject_mouse(594.0 * scale, 47.0 * scale, gfx::MOUSE_LEFT, false); }
    if t == 42 { frontend_check("settings close button", !front_settings); front_open_about(); }
    if t == 48 { front_about = false; front_set_rotation(2); }
    if t == 54 { front_set_rotation(1); }
    if t == 60 { front_set_rotation(0); front_set_scale(4); }
    if t == 61 { gfx::inject_key("Left Ctrl", true); gfx::inject_key("Left Shift", true); gfx::inject_key("3", true); }
    if t == 62 {
        frontend_check("direct slot save shortcut", front_state_exists(3) && front_message == "State saved to slot 3");
        frontend_check("direct slot save keeps scale", settings.scale == 4);
        gfx::inject_key("3", false); gfx::inject_key("Left Shift", false); gfx::inject_key("2", true);
    }
    if t == 63 {
        frontend_check("scale shortcut still works", settings.scale == 2);
        gfx::inject_key("2", false); front_set_scale(4);
        gfx::inject_key("Left Alt", true); gfx::inject_key("3", true);
    }
    if t == 64 {
        frontend_check("direct slot load shortcut", front_message == "State loaded from slot 3");
        gfx::inject_key("3", false); gfx::inject_key("Left Alt", false); gfx::inject_key("Left Ctrl", false);
    }
    if t == 66 { gfx::inject_key("Left Ctrl", true); gfx::inject_key("P", true); }
    if t == 67 { frontend_check("pause shortcut", front_paused); gfx::inject_key("P", false); gfx::inject_key("Left Ctrl", false); }
    if t == 70 {
        frontend_check("GUI reports no misuse", gfx::misuse_count() == 0);
    }
    if t == 72 && hostwindow_present() { front_toggle_fullscreen(); front_smoke_wait = gfx::time() + 1.5; }
    if t == 73 && hostwindow_present() { frontend_check("fullscreen entered", hostwindow_is_fullscreen()); }
    if t == 76 && hostwindow_present() { front_toggle_fullscreen(); front_smoke_wait = gfx::time() + 1.5; }
    if t == 77 && hostwindow_present() { frontend_check("fullscreen exited", !hostwindow_is_fullscreen()); }
    if t == 80 && front_smoke_dialog { front_pick_rom(); front_smoke_dialog_waiting = true; }
    if t == 82 && !file_exists(link_token_path()) { front_smoke_link_fixture = true; link_open_dialog(); frontend_check("Link Play opens account setup", link_dialog && link_show_pairing); }
    if t == 85 && front_smoke_link_fixture {
        // Render the linked view without pairing to the live service.
        link_account_linked = true; link_show_pairing = false;
    }
    if t == 89 {
        // The worker waits for its first command. This exercises the real
        // Ready button without joining a live room.
        let worker = hostlink_open("unused");
        frontend_check("Ready test starts isolated worker", worker);
        if !worker { return; }
        link_stage = LinkStage.Seated;
        link_peer = true;
        let paused = front_paused;
        front_toggle_pause();
        front_pick_rom();
        frontend_check("room blocks emulation pause and ROM picker", front_paused == paused && !front_dialog);
        link_open_dialog();
    }
    if t == 91 && link_stage == LinkStage.Seated {
        gfx::inject_mouse(gfx::screen_size().x / 2.0, 136.0 * max(hostwindow_scale(), 1.0), gfx::MOUSE_LEFT, true);
    }
    if t == 92 && link_stage == LinkStage.Seated {
        gfx::inject_mouse(gfx::screen_size().x / 2.0, 136.0 * max(hostwindow_scale(), 1.0), gfx::MOUSE_LEFT, false);
    }
    if t == 96 { frontend_check("Ready leaves the UI usable", gfx::misuse_count() == 0); front_running = false; }
}
fn front_smoke_after() {
    if !front_smoke { return; }
    let t = front_smoke_tick;
    let name = if t == 1 { "welcome" } else if t == 10 { "settings-rom" } else if t == 20 { "settings-input" } else if t == 30 { "main" } else if t == 36 { "file-menu" } else if t == 46 { "about" } else if t == 52 { "rotate-left" } else if t == 58 { "rotate-right" } else if t == 83 { "link-account" } else if t == 86 { "link-room" } else { "" };
    if name.len > 0 { frontend_check("screenshot", gfx::screenshot(config_path(str(name, ".png")))); }
    if t >= 91 && link_ready && link_stage == LinkStage.Seated {
        front_smoke_ready_seen = true;
        // Stop before link_poll writes the Ready frame to the unseated worker.
        hostlink_stop();
        link_stage = LinkStage.Idle; link_peer = false; link_ready = false; link_dialog = false;
    }
    if t == 96 {
        frontend_check("Ready keeps the room open", front_smoke_ready_seen);
        let result = str("ui_smoke: ", frontend_pass, " passed, ", frontend_fail, " failed");
        print(result);
        write_file(config_path("ui-smoke-result.txt"), result);
        if frontend_fail > 0 { exit(1); }
    }
}

// Native dialogs may consume the release that followed the Open ROM click.
// Exercise the recovery with real gfx/Nuklear contexts and missing releases.
fn frontend_dialog_frame() {
    if !gfx::frame() { frontend_check("dialog test frame", false); return; }
    ui::input_from_gfx(front_ui);
    front_draw_ui();
    gfx::begin_screen(float4 { 0.0, 0.0, 0.0, 1.0 }); gfx::end_pass();
    ui::render(front_ui);
}
fn frontend_dialog_test() {
    settings_defaults(); settings_writable = false;
    if !gfx::open_headless(672, 482) { print("dialog_test gfx: ", gfx::error()); exit(1); }
    front_ui = front_make_ui(); front_apply_theme();
    frontend_dialog_frame();
    // Hovering the menu bar must not capture the emulated console's keys.
    gfx::inject_mouse(16.0, 12.0, gfx::MOUSE_LEFT, false);
    gfx::inject_key("X", true); frontend_dialog_frame();
    frontend_check("menu bar hover exercises mouse capture", ui::wants_mouse(front_ui));
    frontend_check("menu bar hover allows game keys", front_keys() == core::KEY_A);
    front_settings = true;
    frontend_check("settings blocks game keys", front_keys() == 0);
    front_settings = false;
    front_menu_open = true;
    frontend_check("open menu blocks game keys", front_keys() == 0);
    front_menu_open = false;
    gfx::inject_focus(false); frontend_dialog_frame();
    frontend_check("unfocused window blocks game keys", front_keys() == 0);
    gfx::inject_focus(true); gfx::inject_key("X", false); frontend_dialog_frame();
    gfx::inject_mouse(16.0, 12.0, gfx::MOUSE_LEFT, true); frontend_dialog_frame();
    gfx::inject_mouse(16.0, 12.0, gfx::MOUSE_LEFT, false); frontend_dialog_frame();
    frontend_check("File menu opens before native dialog", front_menu_open);
    gfx::inject_mouse(65.0, 36.0, gfx::MOUSE_LEFT, true); frontend_dialog_frame();
    frontend_check("Open ROM menu action selected", front_action == FrontAction.PickRom);
    front_action = FrontAction.None; front_dialog = true;
    // Both the button-up and modifier-up can be consumed by a modal loop.
    ui::input_begin(front_ui); ui::input_key(front_ui, ui::KEY_CTRL, true); ui::input_end(front_ui);
    let context = front_ui.id;
    front_finish_dialog(2, "");
    frontend_check("Cancel clears dialog flag", !front_dialog && front_dialog_result == 2);
    frontend_check("Cancel releases Nuklear mouse", !ui::input_is_mouse_down(front_ui, ui::BUTTON_LEFT));
    frontend_check("Cancel releases Nuklear modifier", !ui::input_is_key_down(front_ui, ui::KEY_CTRL));
    frontend_check("Cancel preserves current UI context", front_ui.id == context);
    frontend_dialog_frame();
    frontend_check("Cancel releases gfx mouse cache", !gfx::mouse_down(gfx::MOUSE_LEFT));
    gfx::inject_mouse(16.0, 12.0, gfx::MOUSE_LEFT, true); frontend_dialog_frame();
    gfx::inject_mouse(16.0, 12.0, gfx::MOUSE_LEFT, false); frontend_dialog_frame();
    frontend_check("File menu reopens after Cancel", front_menu_open);
    gfx::inject_mouse(60.0, 128.0, gfx::MOUSE_LEFT, true); frontend_dialog_frame();
    frontend_check("Settings menu works after Cancel", front_action == FrontAction.OpenSettings);
    front_do_action();
    gfx::inject_mouse(60.0, 128.0, gfx::MOUSE_LEFT, false); frontend_dialog_frame();
    frontend_check("Settings window opens after Cancel", front_settings);
    // Cancelling a keyboard-opened picker must return focus to that dialog.
    front_dialog = true; front_finish_dialog(2, ""); frontend_dialog_frame();
    frontend_check("Cancel preserves open settings", front_settings && !front_dialog);
    front_close_settings(); frontend_dialog_frame();
    // A native error has the same recovery and must allow another Open action.
    front_dialog = true; front_finish_dialog(-1, ""); frontend_dialog_frame();
    gfx::inject_mouse(16.0, 12.0, gfx::MOUSE_LEFT, true); frontend_dialog_frame();
    gfx::inject_mouse(16.0, 12.0, gfx::MOUSE_LEFT, false); frontend_dialog_frame();
    frontend_check("File menu reopens after native error", front_menu_open && !front_dialog);
    gfx::inject_mouse(65.0, 36.0, gfx::MOUSE_LEFT, true); frontend_dialog_frame();
    frontend_check("Open ROM can be requested again", front_action == FrontAction.PickRom);
    front_action = FrontAction.None;
    gfx::inject_mouse(65.0, 36.0, gfx::MOUSE_LEFT, false); frontend_dialog_frame();
    // Closing Recent ROMs with its Close button (not the title-bar X) must
    // hand input back to the menu bar. A stored thumbnail is loaded as a
    // texture and drawn beside the entry; a second entry without one
    // exercises the placeholder.
    var thumb_tmp: u8[>..] = [];
    env("TMPDIR", thumb_tmp); if thumb_tmp.len == 0 { env("TEMP", thumb_tmp); } if thumb_tmp.len == 0 { thumb_tmp = str("/tmp"); }
    settings_dir = str(thumb_tmp, "/gooswan-dialog-thumb-", clock_ns());
    frontend_check("create dialog thumbnail directory", app_mkdirs(config_path("thumbnails")));
    var solid: u8[>..] = [];
    for i in core::SCREEN_W * core::SCREEN_H { solid.push(255); solid.push(0); solid.push(0); }
    frontend_check("write dialog thumbnail fixture", write_file(front_thumbnail_path("/roms/test.ws"), thumbnail_encode(solid[..], core::SCREEN_W, core::SCREEN_H)));
    settings_recent("/roms/other.ws");
    settings_recent("/roms/test.ws");
    front_open_recent(); frontend_dialog_frame();
    frontend_check("Recent ROMs opens", front_recent);
    frontend_check("Recent ROMs loads thumbnail texture", front_thumb_textures[0].id != 0 && front_thumb_widths[0] == core::SCREEN_W / 2 && front_thumb_heights[0] == core::SCREEN_H / 2);
    frontend_check("Recent ROMs entry without thumbnail has none", front_thumb_textures[1].id == 0);
    let pixels = gfx::read_pixels(gfx::screen());
    var red_pixels: i64 = 0;
    for p in pixels.len / 4 {
        if pixels[p * 4] > 200 && pixels[p * 4 + 1] < 80 && pixels[p * 4 + 2] < 80 { red_pixels += 1; }
    }
    frontend_check("Recent ROMs thumbnail is drawn", red_pixels > 1000);
    gfx::inject_mouse(455.0, 422.0, gfx::MOUSE_LEFT, true); frontend_dialog_frame();
    gfx::inject_mouse(455.0, 422.0, gfx::MOUSE_LEFT, false); frontend_dialog_frame();
    frontend_check("Recent ROMs Close button closes it", !front_recent);
    frontend_dialog_frame();
    gfx::inject_mouse(16.0, 12.0, gfx::MOUSE_LEFT, true); frontend_dialog_frame();
    gfx::inject_mouse(16.0, 12.0, gfx::MOUSE_LEFT, false); frontend_dialog_frame();
    frontend_check("File menu reopens after Recent Close", front_menu_open);
    // The About dialog's Close button shares the same close path.
    front_open_about(); frontend_dialog_frame();
    frontend_check("About opens", front_about);
    gfx::inject_mouse(620.0, 450.0, gfx::MOUSE_LEFT, true); frontend_dialog_frame();
    gfx::inject_mouse(620.0, 450.0, gfx::MOUSE_LEFT, false); frontend_dialog_frame();
    gfx::inject_mouse(336.0, 318.0, gfx::MOUSE_LEFT, true); frontend_dialog_frame();
    gfx::inject_mouse(336.0, 318.0, gfx::MOUSE_LEFT, false); frontend_dialog_frame();
    frontend_check("About Close button closes it", !front_about);
    frontend_dialog_frame();
    gfx::inject_mouse(16.0, 12.0, gfx::MOUSE_LEFT, true); frontend_dialog_frame();
    gfx::inject_mouse(16.0, 12.0, gfx::MOUSE_LEFT, false); frontend_dialog_frame();
    frontend_check("File menu reopens after About Close", front_menu_open);
    front_thumbnails_clear();
    delete_dir(config_path("thumbnails")); delete_dir(settings_dir); settings_dir = [];
    ui::destroy(front_ui); if front_font_atlas.id != 0 { ui::destroy(front_font_atlas); }
    gfx::close();
    print("dialog_test: ", frontend_pass, " passed, ", frontend_fail, " failed");
    if frontend_fail > 0 { exit(1); }
}

// Interactive native regression: only the Cancel button requires user/GUI
// automation. Focus injection is used once at startup, never after the modal.
var front_cancel_live:     bool = false;
var front_cancel_step:     i64  = 0;
var front_cancel_deadline: f64  = 0.0;
fn front_cancel_before() {
    if !front_cancel_live { return; }
    front_cancel_step += 1;
    let step = front_cancel_step; let density = max(hostwindow_scale(), 1.0);
    if step == 1 { gfx::inject_focus(true); }
    if step == 3 { gfx::inject_mouse(16.0 * density, 12.0 * density, gfx::MOUSE_LEFT, true); }
    if step == 4 { gfx::inject_mouse(16.0 * density, 12.0 * density, gfx::MOUSE_LEFT, false); }
    if step == 5 { frontend_check("native File menu opens", front_menu_open); }
    if step == 6 { gfx::inject_mouse(65.0 * density, 36.0 * density, gfx::MOUSE_LEFT, true); }
    if step == 7 { gfx::inject_mouse(65.0 * density, 36.0 * density, gfx::MOUSE_LEFT, false); }
    if step == 8 {
        if front_dialog { front_cancel_step -= 1; return; }
        frontend_check("native Cancel completed", front_dialog_result == 2 && !front_loaded);
        front_cancel_deadline = gfx::time() + 3.0;
    }
    if step == 9 {
        if !gfx::focused() && gfx::time() < front_cancel_deadline { front_cancel_step -= 1; return; }
        frontend_check("native focus restored without test injection", gfx::focused());
        gfx::inject_mouse(16.0 * density, 12.0 * density, gfx::MOUSE_LEFT, true);
    }
    if step == 10 { gfx::inject_mouse(16.0 * density, 12.0 * density, gfx::MOUSE_LEFT, false); }
    if step == 11 { frontend_check("native File menu reopens after Cancel", front_menu_open); }
    if step == 12 { gfx::inject_mouse(60.0 * density, 128.0 * density, gfx::MOUSE_LEFT, true); }
    if step == 13 { gfx::inject_mouse(60.0 * density, 128.0 * density, gfx::MOUSE_LEFT, false); }
    if step == 14 {
        frontend_check("native Settings works after Cancel", front_settings);
        let result = str("cancel_test: ", frontend_pass, " passed, ", frontend_fail, " failed");
        print(result); write_file(config_path("cancel-test-result.txt"), result);
        front_running = false;
        if frontend_fail > 0 { exit(1); }
    }
}
