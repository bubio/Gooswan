// Desktop event loop and emulation pacing.
extern fn hostaudio_open(rate: i64) -> bool;
extern fn hostaudio_push(pcm: const i16[:], target: i64);
extern fn hostaudio_queued() -> i64;
extern fn hostaudio_clear();
extern fn hostaudio_volume(value: i64);
extern fn hostaudio_enhance(on: i64);
extern fn hostaudio_set_rate(rate: i64);
extern fn hostaudio_close();
// Queue target in source-rate frames: 53 ms of audio (1272 at 24 kHz,
// 2544 at the enhanced 48 kHz), so pacing keeps the same time budget.
fn front_audio_ahead() -> i64 { return core::audio_rate() * 53 / 1000; }
let FRONT_MAX_RUN: i64 = 8;
var front_audio_ok: bool = false;

let FRONT_FRAME_PERIOD: f64 = (core::FRAME_CYCLES as f64) / core::CPU_HZ;
var front_paused:        bool    = false;
var front_fault:         bool    = false;
var front_section:       i64     = 0;
var front_message:       u8[>..] = [];
var front_message_until: f64     = 0.0;
var front_next_t:        f64     = 0.0;
var front_frames:        i64     = 0;
var front_fps:           i64     = 0;
var front_running:       bool    = true;
var front_menu_open:     bool    = false;
var front_check:         bool    = false;
var front_ff_toggle:     bool    = false;
var front_ff_active:     bool    = false;

fn front_notify(s: const u8[:]) { front_message = str(s); front_message_until = gfx::time() + 5.0; }
fn front_resync() {
    hostaudio_clear(); core::audio_clear();
    front_next_t = gfx::time() + FRONT_FRAME_PERIOD;
}

fn front_toggle_pause() {
    if link_in_room() { front_notify("Leave the room before pausing"); return; }
    front_paused = !front_paused;
    // Toggling Pause/Resume while the slot picker is open is the user's
    // own choice, so closing the picker must not undo it either way.
    if front_states { front_states_paused = false; }
    front_resync();
}

fn front_set_volume() { hostaudio_volume(settings.volume); settings_save(); }
// Enhanced audio: 48 kHz window-averaged APU output plus band-limited
// upsampling and DC blocking. Drain queued samples at the old rate before
// switching the core and the resampler to the new one.
fn front_apply_audio_quality() {
    front_audio_pump();
    core::audio_enhance(settings.enhanced_audio);
    hostaudio_set_rate(core::audio_rate());
    hostaudio_enhance(if settings.enhanced_audio { 1 } else { 0 });
}
fn front_audio_pump() {
    if !front_audio_ok { core::audio_clear(); return; }
    var pcm: i16[>..] = [];
    for i in core::audio_len() { pcm.push(core::audio_sample(i) as! i16); }
    core::audio_clear();
    hostaudio_push(pcm[..], if link_active() { front_audio_ahead() } else { 0 });
}

// Fast-forward at twice play speed while Tab is held, or until toggled
// off from the Emu menu. Unavailable during link play, like rewind.
fn front_fast_forward() -> bool {
    if link_active() || !front_loaded || front_paused || front_fault { return false; }
    if front_ff_toggle { return true; }
    if front_dialog || front_settings || front_about || front_recent || front_states || front_menu_open { return false; }
    return gfx::key_down("Tab");
}
fn front_frame_period(ff: bool) -> f64 { return if ff { FRONT_FRAME_PERIOD / 2.0 } else { FRONT_FRAME_PERIOD }; }
fn front_toggle_fast_forward() {
    if link_active() { front_notify("Fast-forward is unavailable during link play"); return; }
    front_ff_toggle = !front_ff_toggle;
}

fn front_run_frames(max_frames: i64) -> i64 {
    if rewind_held() { return 0; }
    if front_paused || front_fault || front_dialog || !front_loaded {
        front_resync();
        return 0;
    }
    let ff = front_fast_forward();
    if ff != front_ff_active {
        front_ff_active = ff;
        front_resync();
    }
    let period = front_frame_period(ff);
    var ran: i64 = 0;
    while ran < FRONT_MAX_RUN {
        if front_audio_ok && !link_active() && !ff {
            if hostaudio_queued() >= front_audio_ahead() { break; }
        } else {
            let now = gfx::time();
            if now < front_next_t { break; }
            front_next_t += period;
            if now - front_next_t > 0.25 { front_next_t = now + period; }
        }
        var keys = front_keys();
        if front_bios_start > 0 {
            keys |= core::KEY_START;
            front_bios_start -= 1;
        }
        if !core::run_frame(keys) {
            front_fault = true;
            if link_in_room() { link_end("Left Swan Revival because emulation stopped"); }
            front_notify(str("Unsupported opcode ", core::fault_op(), " at ", core::fault_cs(), ":", core::fault_ip()));
            if front_check { front_running = false; }
            break;
        }
        if ff { core::audio_clear(); } else { front_audio_pump(); }
        rewind_capture();
        link_flush();
        ran += 1;
        front_frames += 1;
        if max_frames > 0 && front_frames >= max_frames {
            front_running = false;
            break;
        }
    }
    return ran;
}
fn front_help() {
    print("Gooswan - WonderSwan / WonderSwan Color emulator");
    print("Usage: gooswan [<rom> [<frames> [check]]]");
    print("       gooswan <option>");
    print("");
    print("With no arguments, open the app and choose File > Open ROM.");
    print("<frames> limits emulation to the given number of frames.");
    print("check verifies the presented picture against the emulated framebuffer.");
    print("");
    print("Options:");
    print("  -h, --help          Show this help and exit");
    print("  --self-test         Run settings and input tests without opening a window");
    print("  --dialog-test       Run offscreen dialog-cancellation tests");
    print("  --ui-smoke          Run GUI smoke tests");
    print("  --ui-smoke-dialog   Run GUI smoke tests including the native picker");
    print("  --cancel-test       Open the native picker for a manual cancellation test");
}
fn front_main() {
    let argv = args();
    if argv.len > 1 && (argv[1] == "--help" || argv[1] == "-h") { front_help(); return; }
    if argv.len > 1 && argv[1] == "--dialog-test" { frontend_dialog_test(); return; }
    if argv.len > 1 && argv[1] == "--link-self-test" { link_test_worker(); return; }
    if argv.len > 1 && argv[1] == "--self-test" { frontend_test(); return; }
    var max_frames: i64 = 0;
    if argv.len > 2 {
        let frames, ok = parse_int(argv[2]);
        if ok { max_frames = frames; }
    }
    front_check = argv.len > 3 && argv[3] == "check";
    front_smoke = argv.len > 1 && (argv[1] == "--ui-smoke" || argv[1] == "--ui-smoke-dialog");
    front_smoke_dialog = argv.len > 1 && argv[1] == "--ui-smoke-dialog";
    front_cancel_live = argv.len > 1 && argv[1] == "--cancel-test";
    if argv.len > 1 && argv[1].len > 0 && argv[1][0] == '-' && !front_smoke && !front_cancel_live {
        print("Unknown option: ", argv[1]);
        print("Run gooswan --help for usage.");
        exit(1);
    }
    settings_load();
    let w, h = front_video_size();
    hostplatform_init();
    if !gfx::open("Gooswan", w * settings.scale, (if front_check { h * settings.scale } else { front_window_height(h, settings.scale) }), gfx::NO_VSYNC | gfx::WINDOW_RESIZABLE) { print("gfx: ", gfx::error()); exit(3); }
    hostplatform_open();
    hostwindow_icon(embed_file("../assets/icons/gooswan.bmp"), embed_file("../assets/icons/gooswan-macos.bmp"));
    front_resize();
    front_ui = front_make_ui();
    if front_ui.id == 0 { print("ui: ", ui::error()); exit(3); }
    front_apply_theme();
    if !front_check { front_resize(); }
    front_audio_ok = hostaudio_open(core::audio_rate());
    hostaudio_volume(settings.volume);
    front_apply_audio_quality();
    if settings_notice.len > 0 { front_notify(settings_notice); }
    if front_smoke {
        var image: u8[65536] = [0; 65536]; image[65520] = 0xF4;
        let path = config_path("smoke.ws");
        if !write_file(path, image[..]) { print("cannot write smoke fixture"); exit(1); }
        front_smoke_rom_path = str(path);
    } else if argv.len > 1 && !front_cancel_live { front_load(argv[1]); }
    else if !front_cancel_live { front_open_last_rom(); }
    if settings.fullscreen && !front_check { front_toggle_fullscreen(); }
    if front_check {
        if !front_loaded { exit(1); }
        let check_w, check_h = front_video_size();
        hostwindow_size(check_w * 3, check_h * 3);
    }
    var video = front_video_open();
    var fps_time = gfx::time();
    var fps_frame: i64 = 0;
    // The window may not be ready to take focus until the first frame is presented.
    var startup_frames: i64 = 0;
    while front_running && gfx::frame() {
        if startup_frames < 2 {
            startup_frames += 1;
            if startup_frames == 2 { hostwindow_restore_focus(); }
        }
        if front_dialog_focus_pending && hostwindow_focused() {
            if !gfx::focused() { gfx::inject_focus(true); }
            front_dialog_focus_pending = false;
        }
        hostpad_poll();
        front_scale_ui();
        front_theme_poll();
        ui::input_from_gfx(front_ui);
        front_shortcuts();
        front_smoke_before();
        front_cancel_before();
        front_poll_dialog();
        front_poll_drop();
        link_poll();
        if !front_check { front_draw_ui(); }
        front_do_action();
        for b in 26 { front_pad_previous[b] = hostpad_down(b); }
        front_update_fullscreen();
        if front_run_frames(max_frames) == 0 { sleep_ms(1); }

        let now = gfx::time();
        if now - fps_time >= 1.0 {
            front_fps = ((front_frames - fps_frame) / (now - fps_time)) as! i64;
            fps_frame = front_frames;
            fps_time = now;
        }
        front_draw_video(video);
        if !front_check { ui::render(front_ui); }
        front_smoke_after();
    }
    if front_check {
        let bad = front_video_mismatches(video);
        print("frontcheck: mismatches=", bad, " of ", core::SCREEN_W * core::SCREEN_H, " after ", front_frames, " frames");
        if bad != 0 || front_fault { front_save_media(); hostaudio_close(); exit(1); }
    }
    hostlink_stop();
    front_save_resume();
    front_save_media(); settings_save();
    hostaudio_close(); hostplatform_close(); ui::destroy(front_ui);
    if front_font_atlas.id != 0 { ui::destroy(front_font_atlas); }
    gfx::close();
}
