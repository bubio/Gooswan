// v2026.4's UI adapter clears Nuklear's retained read-only flag when a
// WINDOW_NO_INPUT window becomes interactive again. Use one neutral frame
// after a modal loop to repair popup/window input state without losing layout.
fn front_window_flags(flags: i64) -> i64 {
    return flags | (if front_ui_recover_input { ui::WINDOW_NO_INPUT } else { 0 });
}
// The frame that closes a menu still belongs to that menu: do not forward
// its click/release to a window behind it.
var front_menu_blocks_input: bool = false;
fn front_content_window_flags(flags: i64) -> i64 {
    return front_window_flags(flags | (if front_menu_blocks_input { ui::WINDOW_NO_INPUT } else { 0 }));
}
// Compact menus and sectioned dialogs, following UsaProject's Nuklear patterns.
var front_settings_reopen: bool = false;
var front_about_reopen:    bool = false;
var front_recent:          bool = false;
var front_recent_reopen:   bool = false;
var front_states:          bool = false;
var front_states_reopen:   bool = false;
var front_states_saving:   bool = true;
var front_states_paused:   bool = false;
var front_pre_mute:        i64  = 100;

// Measure the same rows that are drawn, in logical pixels using the active font.
enum FrontAction {
    None, PickRom, LoadRom, ClearHistory, SaveState, LoadState, SaveScreenshot, OpenSettings,
    OpenAbout, OpenLink, Quit, TogglePause, Reset, StartFresh, ToggleFastForward, StartBios, ToggleFullscreen,
    OpenBiosDirectory, CloseSettings, OpenRecent,
    SaveStateSlot { value: i64 }, LoadStateSlot { value: i64 },
    Scale { value: i64 }, Rotate { value: i64 }, Filter { value: i64 },
}
var front_action = FrontAction.None;
var front_open_path: u8[>..] = [];

struct FrontMenuItem { title: const u8[:], shortcut: const u8[:], action: FrontAction, enabled: bool, checked: bool = false }
struct FrontMenuSize { width: f32 = 0.0, height: f32 = 0.0 }
fn front_menu_style() -> ui::Style {
    var s = ui::style(front_ui);
    s.window.padding = float2 { 4.0, 2.0 };
    s.window.spacing = float2 { 2.0, 2.0 };
    // Menu bar and status bar are darker than the dialogs.
    s.window.background = UI_BAR;
    s.window.fixed_background = ui::style_item_color(s.window.background);
    // Item backgrounds (behind the text) are as dark as the bar; only hover is lighter.
    s.menu_button.normal = ui::style_item_color(s.window.background);
    s.menu_button.border_color = s.window.background;
    return s;
}
fn front_menu_row_height() -> f32 {
    let s = ui::style(front_ui);
    return ui::info(ui::font(front_ui)).height + 2.0 * (s.menu_button.padding.y + s.menu_button.border);
}
fn front_menu_text_width(text: const u8[:]) -> f32 { return ui::text_width(ui::font(front_ui), text); }
fn front_menu_button_width(text: const u8[:], style: ui::StyleButton) -> f32 {
    return front_menu_text_width(text) + 2.0 * (style.padding.x + style.border);
}
fn front_menu_separator_height() -> f32 { return ui::style(front_ui).window.spacing.y * 2.0 + 1.0; }
fn front_menu_has_checks(items: const FrontMenuItem[:]) -> bool {
    for item in items { if item.checked { return true; } }
    return false;
}
fn front_menu_measure(items: const FrontMenuItem[:]) -> FrontMenuSize {
    let s = ui::style(front_ui);
    var size = FrontMenuSize {};
    var shortcut_width: f32 = 0.0;
    for item in items {
        if item.action == FrontAction.None { size.height += front_menu_separator_height(); }
        else {
            size.height += front_menu_row_height();
            size.width = max(size.width, front_menu_text_width(item.title));
            shortcut_width = max(shortcut_width, front_menu_text_width(item.shortcut));
        }
        size.height += s.window.spacing.y;
    }
    // Reserve separate label and shortcut columns with a readable minimum gap.
    if shortcut_width > 0.0 { size.width += ui::info(ui::font(front_ui)).height + shortcut_width; }
    if front_menu_has_checks(items) { size.width += ui::info(ui::font(front_ui)).height; }
    size.width += 2.0 * (s.menu_button.padding.x + s.menu_button.border);
    return size;
}
// Groups reserve scrollbar space even when the content fits. Include it in the
// natural size, then limit only the viewport when the host window is smaller.
fn front_menu_popup_size(content: FrontMenuSize, ww: f32, hh: f32) -> float2, f32 {
    let s = ui::style(front_ui).window;
    let anchor = ui::widget_bounds(front_ui);
    let outer = 2.0 * (s.menu_padding.y + s.menu_border) + s.spacing.y;
    let body = content.height + 2.0 * s.group_padding.y + s.scrollbar_size.y;
    let width = content.width + 2.0 * (s.group_padding.x + s.menu_padding.x + s.menu_border) + s.scrollbar_size.x;
    let height = min(body + outer, max(hh - anchor.y - anchor.h - s.spacing.y, outer + 1.0));
    return float2 { min(width, max(ww - anchor.x - s.spacing.x, 1.0)), height }, max(height - outer, 1.0);
}
// Drop-down menus use about half the default padding and spacing. The menu bar
// keeps the regular style so its height is unchanged.
fn front_popup_style() -> ui::Style {
    var s = ui::style(front_ui);
    s.window.group_padding = float2 { s.window.group_padding.x / 2.0, s.window.group_padding.y / 2.0 };
    s.window.menu_padding = float2 { s.window.menu_padding.x / 2.0, s.window.menu_padding.y / 2.0 };
    s.window.spacing = float2 { s.window.spacing.x / 2.0, s.window.spacing.y / 2.0 };
    s.menu_button.padding = float2 { s.menu_button.padding.x, s.menu_button.padding.y / 2.0 };
    return s;
}
fn front_action_menu(label: const u8[:], id: const u8[:], items: const FrontMenuItem[:], ww: f32, hh: f32) {
    let c = front_ui;
    let saved = ui::style(c); var popup = front_popup_style();
    // Reserve scrollbar space only when the menu is taller than the window.
    popup.window.scrollbar_size = float2 { 0.0, 0.0 }; ui::set_style(c, popup);
    let natural = front_menu_measure(items);
    var size, body = front_menu_popup_size(natural, ww, hh);
    if body < natural.height + 2.0 * popup.window.group_padding.y - 0.5 {
        popup.window.scrollbar_size = saved.window.scrollbar_size; ui::set_style(c, popup);
        size, body = front_menu_popup_size(natural, ww, hh);
    }
    let checks = front_menu_has_checks(items);
    if ui::menu_begin_label(c, label, ui::TEXT_LEFT, size) {
        front_menu_open = true;
        ui::layout_row_dynamic(c, body, 1);
        if ui::group_begin(c, id, 0) {
            for item in items {
                if item.action == FrontAction.None { front_menu_sep(); }
                else {
                    ui::layout_row_dynamic(c, front_menu_row_height(), 1);
                    front_item(item.title, item.shortcut, item.action, item.enabled, checks, item.checked);
                }
            }
            ui::group_end(c);
        }
        if front_action != FrontAction.None { ui::menu_close(c); }
        ui::menu_end(c);
    }
    ui::set_style(c, saved);
}
fn front_item(title: const u8[:], shortcut: const u8[:], action: FrontAction, enabled: bool, checks: bool, checked: bool) {
    let c = front_ui;
    if !enabled { ui::widget_disable_begin(c); }
    let bounds = ui::widget_bounds(c);
    var item_style = ui::style(c).menu_button; item_style.text_alignment = ui::TEXT_LEFT as u32;
    let inset = item_style.padding.x + item_style.border;
    if checks { item_style.padding.x += ui::info(ui::font(c)).height; }
    if ui::button_label_styled(c, item_style, title) && enabled { front_action = action; }
    if checked {
        let x = bounds.x + inset; let y = bounds.y + bounds.h / 2.0;
        ui::stroke_line(c, x, y, x + 3.0, y + 3.0, 1.5, UI_TEXT);
        ui::stroke_line(c, x + 3.0, y + 3.0, x + 9.0, y - 4.0, 1.5, UI_TEXT);
    }
    if shortcut.len > 0 {
        let width = ui::text_width(ui::font(c), shortcut);
        ui::draw_text(c, ui::rect(bounds.x + bounds.w - width - inset, bounds.y, width, bounds.h), shortcut, ui::font(c), UI_CLEAR, UI_MUTED);
    }
    if !enabled { ui::widget_disable_end(c); }
}
fn front_menu_sep() {
    let c = front_ui;
    ui::layout_row_dynamic(c, front_menu_separator_height(), 1);
    let state, r = ui::widget(c);
    let inset = ui::style(c).menu_button.padding.x;
    if state != 0 { ui::stroke_line(c, r.x + inset, r.y + r.h / 2.0, r.x + r.w - inset, r.y + r.h / 2.0, 1.0, UI_BORDER); }
}
fn front_prepare_dialog(name: const u8[:], bounds: ui::Rect, reopen: bool) {
    ui::window_show(front_ui, name, ui::SHOWN);
    if reopen { ui::window_set_bounds(front_ui, name, bounds); ui::window_set_focus(front_ui, name); }
}
fn front_open_about() {
    if front_settings { front_close_settings(); }
    front_capture = -1; front_close_recent(); front_close_states(true); link_close_dialog();
    front_about = true; front_about_reopen = true;
}
fn front_open_recent() {
    if front_settings { front_close_settings(); }
    front_capture = -1; front_close_about(); front_close_states(true); link_close_dialog();
    // Refresh the running ROM's thumbnail first, so its row shows the
    // current frame rather than the one from when it was last left.
    front_capture_thumbnail();
    front_thumbnails_load();
    front_recent = true; front_recent_reopen = true;
}
fn front_open_states(saving: bool) {
    if front_settings { front_close_settings(); }
    front_capture = -1; front_close_about(); front_close_recent(); link_close_dialog(); front_close_states(true);
    front_states = true; front_states_reopen = true; front_states_saving = saving;
    // Opening the picker pauses like the user's own Pause, remembering
    // whether it did so: saving, loading or closing the picker yourself
    // then resumes, unless emulation was already paused beforehand.
    front_states_paused = front_loaded && !link_in_room() && !front_paused;
    if front_states_paused { front_paused = true; front_resync(); }
}
fn front_close_states(resume: bool) {
    // Only the picker's own pause is undone, and only on a user close:
    // shrinking below x2 closes it without resuming.
    if resume && front_states && front_states_paused && front_paused { front_paused = false; front_resync(); }
    if front_states { front_hide_dialog(if front_states_saving { "Save State" } else { "Load State" }); }
    front_states = false;
    front_states_paused = false;
}
fn front_draw_ui() {
    let c = front_ui;
    let recovering_input = front_ui_recover_input;
    front_menu_blocks_input = front_menu_open;
    front_menu_open = false;
    let screen = gfx::screen_size(); let density = max(hostwindow_scale(), 1.0);
    let ww = screen.x / density; let hh = screen.y / density;
    // Background chrome does not compete with the foreground dialog for focus.
    let saved = ui::style(c); let chrome = front_menu_style();
    ui::set_style(c, chrome);
    if front_chrome_visible() {
        ui::window_set_bounds(c, "Menu", ui::rect(0.0, 0.0, ww, FRONT_MENU_HEIGHT));
        if ui::begin(c, "Menu", ui::rect(0.0, 0.0, ww, FRONT_MENU_HEIGHT), front_window_flags(ui::WINDOW_NO_SCROLLBAR)) {
            let file_items: FrontMenuItem[11] = [
                FrontMenuItem { "Open ROM...", "Ctrl+O", FrontAction.PickRom, !front_dialog && !link_in_room() },
                FrontMenuItem { "Open Recent...", "", FrontAction.OpenRecent, settings.recent_count > 0 },
                FrontMenuItem { "", "", FrontAction.None, false },
                FrontMenuItem { "Save State...", "Ctrl+S", FrontAction.SaveState, front_path.len > 0 && !link_active() },
                FrontMenuItem { "Load State...", "Ctrl+L", FrontAction.LoadState, front_path.len > 0 && !link_active() },
                FrontMenuItem { "Save Screenshot", "F12", FrontAction.SaveScreenshot, front_loaded },
                FrontMenuItem { "", "", FrontAction.None, false },
                FrontMenuItem { "Settings...", "Ctrl+,", FrontAction.OpenSettings, true },
                FrontMenuItem { "About Gooswan...", "", FrontAction.OpenAbout, true },
                FrontMenuItem { "", "", FrontAction.None, false },
                FrontMenuItem { "Quit", "Ctrl+Q", FrontAction.Quit, true },
            ];
            let emu_items: FrontMenuItem[7] = [
                FrontMenuItem { if front_paused { "Resume" } else { "Pause" }, "Ctrl+P", FrontAction.TogglePause, front_loaded && !link_in_room() },
                FrontMenuItem { "Reset", "Ctrl+R", FrontAction.Reset, front_loaded },
                FrontMenuItem { "Start Fresh", "", FrontAction.StartFresh, front_path.len > 0 && !link_active() },
                FrontMenuItem { "Fast Forward 2x", "Tab", FrontAction.ToggleFastForward, front_loaded && !link_active(), front_ff_toggle },
                FrontMenuItem { "", "", FrontAction.None, false },
                FrontMenuItem { "BIOS Settings...", "", FrontAction.StartBios, true },
                FrontMenuItem { "Link Play...", "", FrontAction.OpenLink, true },
            ];
            let view_items: FrontMenuItem[14] = [
                FrontMenuItem { "Scale 1x", "Ctrl+1", FrontAction.Scale { value: 1 }, true, settings.scale == 1 },
                FrontMenuItem { "Scale 2x", "Ctrl+2", FrontAction.Scale { value: 2 }, true, settings.scale == 2 },
                FrontMenuItem { "Scale 3x", "Ctrl+3", FrontAction.Scale { value: 3 }, true, settings.scale == 3 },
                FrontMenuItem { "Scale 4x", "Ctrl+4", FrontAction.Scale { value: 4 }, true, settings.scale == 4 },
                FrontMenuItem { "", "", FrontAction.None, false },
                FrontMenuItem { "Fullscreen", "F11", FrontAction.ToggleFullscreen, true, hostwindow_is_fullscreen() },
                FrontMenuItem { "", "", FrontAction.None, false },
                FrontMenuItem { "Normal", "Ctrl+Up", FrontAction.Rotate { value: 0 }, true, settings.rotation == 0 },
                FrontMenuItem { "Rotate Left", "Ctrl+Left", FrontAction.Rotate { value: 2 }, true, settings.rotation == 2 },
                FrontMenuItem { "Rotate Right", "Ctrl+Right", FrontAction.Rotate { value: 1 }, true, settings.rotation == 1 },
                FrontMenuItem { "", "", FrontAction.None, false },
                FrontMenuItem { "Nearest", "", FrontAction.Filter { value: 0 }, true, settings.filter == 0 },
                FrontMenuItem { "Bilinear", "", FrontAction.Filter { value: 1 }, true, settings.filter == 1 },
                FrontMenuItem { "Smooth", "", FrontAction.Filter { value: 2 }, true, settings.filter == 2 },
            ];
            ui::menubar_begin(c);
            // Extra space belongs to header cells, not to the popup item spacing.
            let gap = ui::info(ui::font(c)).height * 0.75;
            let widths: f32[3] = [front_menu_button_width("File", chrome.menu_button) + gap,
                front_menu_button_width("Emu", chrome.menu_button) + gap, front_menu_button_width("View", chrome.menu_button) + gap];
            ui::layout_row(c, ui::STATIC, front_menu_row_height(), widths[..]);
            front_action_menu("File", "FileActions", file_items[..], ww, hh);
            front_action_menu("Emu", "EmuActions", emu_items[..], ww, hh);
            front_action_menu("View", "ViewActions", view_items[..], ww, hh);
            ui::menubar_end(c);
        }
        ui::end(c);
        front_menu_blocks_input = front_menu_blocks_input || front_menu_open;
        front_draw_status(ww, hh);
    }
    ui::set_style(c, saved);
    if !front_loaded && !front_settings && !front_about && !front_recent && !front_states && !link_dialog { front_draw_welcome(ww, hh); }
    if front_settings { front_draw_settings(ww, hh); }
    if front_recent { front_draw_recent(ww, hh); }
    if front_states { front_draw_states(ww, hh); }
    if front_about { front_draw_about(ww, hh); }
    if link_dialog { link_draw_dialog(ww, hh); }
    // The Settings X button can request recovery while this frame is drawn.
    // Leave that request for the next complete frame instead of discarding it.
    if recovering_input { front_ui_recover_input = false; }
}
fn front_draw_status(ww: f32, hh: f32) {
    let c = front_ui;
    ui::window_set_bounds(c, "Status", ui::rect(0.0, hh - FRONT_STATUS_HEIGHT, ww, FRONT_STATUS_HEIGHT));
    if ui::begin(c, "Status", ui::rect(0.0, hh - FRONT_STATUS_HEIGHT, ww, FRONT_STATUS_HEIGHT), front_window_flags(ui::WINDOW_NO_SCROLLBAR | ui::WINDOW_BACKGROUND | ui::WINDOW_NO_INPUT)) {
        let right: f32 = if ww >= 400.0 { 240.0 } else { 118.0 };
        ui::layout_row_begin(c, ui::STATIC, 18.0, if ww >= 400.0 { 7 } else { 3 });
        ui::layout_row_push(c, max(ww - right - 18.0, 40.0));
        if front_message.len > 0 && gfx::time() < front_message_until { ui::label(c, front_message, ui::TEXT_LEFT); }
        else if !front_loaded { ui::label_colored(c, "Ready", ui::TEXT_LEFT, UI_MUTED); }
        else { ui::label(c, str(front_label, if front_fault { " - stopped" } else if front_paused { " - paused" } else { "" }), ui::TEXT_LEFT); }
        if ww >= 400.0 {
            ui::layout_row_push(c, 10.0); front_status_divider();
            ui::layout_row_push(c, 54.0); ui::label_colored(c, if !front_loaded { "--" } else if core::is_mono() { "Mono" } else if front_bios_kind == 3 { "Crystal" } else { "Color" }, ui::TEXT_CENTERED, UI_MUTED);
            ui::layout_row_push(c, 10.0); front_status_divider();
        }
        ui::layout_row_push(c, 22.0); front_volume_icon();
        ui::layout_row_push(c, 78.0); front_volume_slider();
        if ww >= 400.0 { ui::layout_row_push(c, 62.0); ui::label_colored(c, str(front_fps, " FPS"), ui::TEXT_RIGHT, UI_MUTED); }
        ui::layout_row_end(c);
    }
    ui::end(c);
}
fn front_status_divider() {
    let state, r = ui::widget(front_ui);
    if state != 0 { ui::stroke_line(front_ui, r.x + r.w / 2.0, r.y + 2.0, r.x + r.w / 2.0, r.y + r.h - 2.0, 1.0, UI_BORDER); }
}
fn front_volume_icon() {
    let c = front_ui; let state, r = ui::widget(c);
    if state == 0 { return; }
    if !front_menu_blocks_input && !front_settings && !front_about && !front_recent && ui::input_is_mouse_pressed(c, ui::BUTTON_LEFT) && ui::input_is_mouse_hovering_rect(c, r) {
        if settings.volume > 0 { front_pre_mute = settings.volume; settings.volume = 0; }
        else { settings.volume = max(front_pre_mute, 1); }
        front_set_volume();
    }
    let col = if settings.volume == 0 { UI_MUTED } else { UI_TEXT };
    let cy = r.y + r.h / 2.0;
    ui::fill_rect(c, ui::rect(r.x + 2.0, cy - 3.0, 4.0, 6.0), 0.0, col);
    let points: float2[4] = [float2 { r.x + 6.0, cy - 3.0 }, float2 { r.x + 6.0, cy + 3.0 }, float2 { r.x + 11.0, cy + 6.0 }, float2 { r.x + 11.0, cy - 6.0 }];
    ui::fill_polygon(c, points[..], col);
    if settings.volume == 0 { ui::stroke_line(c, r.x + 14.0, cy - 4.0, r.x + 20.0, cy + 4.0, 1.5, ui::Color { 221, 96, 87, 255 }); }
    else { ui::stroke_arc(c, r.x + 11.0, cy, 6.0, -0.7, 0.7, 1.2, col); }
}
var front_volume_drag: bool = false;
fn front_volume_slider() {
    let c = front_ui; let state, r = ui::widget(c);
    if state == 0 { return; }
    if ui::input_is_mouse_pressed(c, ui::BUTTON_LEFT) && ui::input_is_mouse_hovering_rect(c, r) && !front_menu_blocks_input && !front_settings && !front_about && !front_recent { front_volume_drag = true; }
    if (!ui::input_is_mouse_down(c, ui::BUTTON_LEFT) || front_menu_blocks_input) && front_volume_drag { front_volume_drag = false; settings_save(); }
    let left = r.x + 5.0; let width = max(r.w - 10.0, 1.0); let cy = r.y + r.h / 2.0;
    if front_volume_drag {
        let mouse = gfx::mouse_pos(); let density = max(hostwindow_scale(), 1.0);
        let value = clamp(((mouse.x / density - left) * 100.0 / width) as! i64, 0, 100);
        if value != settings.volume { settings.volume = value; hostaudio_volume(value); }
    }
    ui::stroke_line(c, left, cy, left + width, cy, 3.0, UI_TRACK);
    let knob = left + width * settings.volume / 100.0;
    ui::stroke_line(c, left, cy, knob, cy, 3.0, UI_MUTED);
    ui::fill_circle(c, ui::rect(knob - 4.0, cy - 4.0, 8.0, 8.0), UI_TEXT);
}
fn front_draw_welcome(ww: f32, hh: f32) {
    let c = front_ui; let w = min(380.0, ww - 24.0);
    // Menu and status bar are hidden in small windows; use the full height then.
    let top = if front_chrome_visible() { FRONT_MENU_HEIGHT } else { 0.0 };
    let avail = hh - (if front_chrome_visible() { front_chrome_height() } else { 0.0 });
    let h = min(120.0, avail - 8.0);
    let saved = ui::style(c); var clear = saved;
    clear.window.fixed_background = ui::style_item_color(UI_WELCOME);
    ui::set_style(c, clear);
    if ui::begin(c, "Welcome", ui::rect((ww - w) / 2.0, top + (avail - h) / 2.0, w, h), front_content_window_flags(ui::WINDOW_NO_SCROLLBAR | ui::WINDOW_BACKGROUND)) {
        ui::layout_row_dynamic(c, 28.0, 1); ui::label(c, "Gooswan", ui::TEXT_CENTERED);
        ui::layout_row_dynamic(c, 22.0, 1); ui::label_colored(c, str("Version ", front_version()), ui::TEXT_CENTERED, UI_MUTED);
        front_gap(8.0); ui::layout_row_dynamic(c, 28.0, 1);
        if ui::button_label(c, "Open ROM...") { front_action = FrontAction.PickRom; }
    }
    ui::end(c); ui::set_style(c, saved);
}
// Settings content width, used to size wrapped notes. Narrow windows stack controls.
var front_set_w: f32 = 552.0;
fn front_set_narrow() -> bool { return front_set_w < 420.0; }
fn front_note_height(text: const u8[:], width: f32) -> f32 {
    let lines = (front_menu_text_width(text) * 1.2 / max(width, 40.0)) as! i64 + 1;
    return lines * 18.0;
}
// Muted wrapped note inside a nested group.
fn front_note(text: const u8[:]) {
    ui::layout_row_dynamic(front_ui, front_note_height(text, front_set_w - 70.0), 1);
    ui::label_colored_wrap(front_ui, text, UI_MUTED);
}
// Same, in the built-in font (file names with underscores).
fn front_note_plain(text: const u8[:]) {
    if front_font_plain.id == 0 { front_note(text); return; }
    ui::style_push_font(front_ui, front_font_plain);
    front_note(text);
    ui::style_pop_font(front_ui);
}
fn front_draw_settings(ww: f32, hh: f32) {
    let c = front_ui; let w = min(552.0, ww - 16.0); let h = min(414.0, hh - 64.0);
    front_set_w = w;
    let saved_text: const u8[:] = if settings_writable { "Changes are saved automatically." } else { "settings.toml needs repair; writes disabled." };
    let narrow = front_set_narrow();
    let footer_note = if narrow { front_note_height(saved_text, w - 24.0) } else { 0.0 };
    front_prepare_dialog("Settings", ui::rect((ww - w) / 2.0, FRONT_MENU_HEIGHT + (hh - front_chrome_height() - h) / 2.0, w, h), front_settings_reopen);
    front_settings_reopen = false;
    if ui::begin(c, "Settings", ui::rect((ww - w) / 2.0, 34.0, w, h), front_content_window_flags(ui::WINDOW_BORDER | ui::WINDOW_TITLE | ui::WINDOW_MOVABLE | ui::WINDOW_CLOSABLE | ui::WINDOW_NO_SCROLLBAR)) {
        ui::layout_row_dynamic(c, 26.0, 3);
        if front_tab("ROM", front_section == 0) { front_section = 0; front_capture = -1; }
        if front_tab("Input", front_section == 1) { front_section = 1; }
        if front_tab("A/V", front_section == 2) { front_section = 2; front_capture = -1; }
        ui::layout_row_dynamic(c, max(h - 112.0 - (if narrow { footer_note + 4.0 } else { 0.0 }), 70.0), 1);
        if ui::group_begin(c, "SettingsBody", 0) {
            if front_section == 0 { front_rom_settings(); }
            else if front_section == 1 { front_input_settings(); }
            else { front_audio_settings(); }
            front_gap(14.0); ui::group_end(c);
        }
        if narrow {
            ui::layout_row_dynamic(c, footer_note, 1); ui::label_colored_wrap(c, saved_text, UI_MUTED);
            ui::layout_row_dynamic(c, 26.0, 1);
            if ui::button_label(c, "Close") { front_action = FrontAction.CloseSettings; }
        } else {
            ui::layout_row_begin(c, ui::STATIC, 26.0, 2);
            ui::layout_row_push(c, max(w - 122.0, 60.0));
            ui::label_colored(c, saved_text, ui::TEXT_LEFT, UI_MUTED);
            ui::layout_row_push(c, 88.0); if ui::button_label(c, "Close") { front_action = FrontAction.CloseSettings; }
            ui::layout_row_end(c);
        }
    }
    ui::end(c);
    if ui::window_is_hidden(c, "Settings") { front_close_settings(); }
}
fn front_rom_settings() {
    let c = front_ui;
    let boot_note: const u8[:] = "Applies when you open or reset a ROM.";
    let bios_note: const u8[:] = "Use ws_irom.bin, wsc_irom.bin or wc_irom.bin.";
    if front_box("BootMode", "Startup", 156.0 + front_note_height(boot_note, front_set_w - 70.0)) {
        ui::layout_row_dynamic(c, 22.0, 1);
        let modes: const u8[:][4] = [if front_set_narrow() { "Direct boot" } else { "Direct boot without BIOS" }, "WonderSwan", "WonderSwan Color", "SwanCrystal"];
        for i in 4 { if ui::option_label(c, modes[i], settings.bios == i) && settings.bios != i { settings.bios = i; settings_save(); } }
        front_note(boot_note);
        ui::group_end(c);
    }
    let resume_note: const u8[:] = "On exit or switching ROMs, Gooswan saves where you are for each game. Launching Gooswan reopens the last game where you left off, and opening any game again resumes it too. Reset starts from the beginning.";
    if front_box("ResumeBox", "Resume", 62.0 + front_note_height(resume_note, front_set_w - 70.0)) {
        ui::layout_row_dynamic(c, 22.0, 1);
        if ui::checkbox_label(c, "Resume where you left off", settings.resume) { settings_save(); }
        front_note(resume_note);
        ui::group_end(c);
    }
    if front_box("BiosFiles", "BIOS ROMs", 80.0 + front_note_height(bios_note, front_set_w - 70.0)) {
        ui::layout_row_dynamic(c, 26.0, 1);
        if ui::button_label(c, "Open ROM Directory") { front_action = FrontAction.OpenBiosDirectory; }
        front_note_plain(bios_note);
        ui::group_end(c);
    }
}
fn front_pad_label(button: i64) -> u8[>..] {
    let names: const u8[:][15] = ["South", "East", "West", "North", "Back", "Guide", "Start", "Left stick", "Right stick", "L shoulder", "R shoulder", "D-pad Up", "D-pad Down", "D-pad Left", "D-pad Right"];
    if button < 0 { return str("Unbound"); }
    if button < 15 { return str(names[button]); }
    var name: u8[64] = [0; 64]; let n = hostpad_button_name(button, name[..]); return str(name[..min(n, 64)]);
}
fn front_audio_settings() {
    let c = front_ui;
    let video_note: const u8[:] = "Smooth keeps letters and edges crisp, visibly sharper than Bilinear.";
    if front_box("VideoFilter", "Video", 132.0 + front_note_height(video_note, front_set_w - 70.0)) {
        ui::layout_row_dynamic(c, 22.0, 1);
        let filters: const u8[:][3] = ["Nearest", "Bilinear", "Smooth"];
        for i in 3 { if ui::option_label(c, filters[i], settings.filter == i) && settings.filter != i { settings.filter = i; settings_save(); } }
        front_note(video_note);
        ui::group_end(c);
    }
    let audio_note: const u8[:] = "48 kHz window-averaged output with DC blocking; reduces aliasing in fast waveforms and PCM voice. Turn off for the original 24 kHz sample output.";
    if front_box("AudioQuality", "Audio", 62.0 + front_note_height(audio_note, front_set_w - 70.0)) {
        ui::layout_row_dynamic(c, 22.0, 1);
        if ui::checkbox_label(c, "Enhanced audio", settings.enhanced_audio) { front_apply_audio_quality(); settings_save(); }
        front_note(audio_note);
        ui::group_end(c);
    }
    if front_box("Appearance", "Theme", 206.0) {
        ui::layout_row_dynamic(c, 22.0, 1);
        let names: const u8[:][3] = ["System", "Light", "Dark"];
        for i in 3 {
            if ui::option_label(c, names[i], settings.theme == i) && settings.theme != i {
                settings.theme = i; front_apply_theme(); settings_save();
            }
        }
        ui::layout_row_dynamic(c, 22.0, 1); ui::label_colored(c, "Accent color", ui::TEXT_LEFT, UI_MUTED);
        ui::layout_row_dynamic(c, 28.0, 5);
        for i in 5 {
            let saved = ui::style(c); var swatch = saved;
            if settings.accent == i { swatch.button.border = 2.0; swatch.button.border_color = UI_TEXT; }
            ui::set_style(c, swatch);
            let clicked = ui::button_color(c, FRONT_ACCENTS[i]);
            ui::set_style(c, saved);
            if clicked && settings.accent != i { settings.accent = i; front_apply_theme(); settings_save(); }
        }
        ui::group_end(c);
    }
}
fn front_input_settings() {
    let c = front_ui;
    if front_box("InputBehavior", "Orientation", 72.0) {
        ui::layout_row_dynamic(c, 22.0, 1);
        if ui::checkbox_label(c, if front_set_narrow() { "Rotate d-pad" } else { "Rotate directional input with screen" }, settings.rotate_input) { settings_save(); }
        ui::group_end(c);
    }
    let narrow = front_set_narrow();
    if front_box("InputBindings", "Button mappings", if narrow { 11.0 * 52.0 + 120.0 } else { 442.0 }) {
        var name: u8[256] = [0; 256]; let n = hostpad_name(name[..]);
        if narrow { ui::layout_row_dynamic(c, 40.0, 1); ui::label_colored_wrap(c, name[..min(n, 256)], UI_MUTED); }
        else { ui::layout_row_dynamic(c, 22.0, 1); ui::label_colored(c, name[..min(n, 256)], ui::TEXT_LEFT, UI_MUTED); }
        let widths: f32[3] = [0.15, 0.42, 0.43];
        if narrow {
            ui::layout_row_dynamic(c, 20.0, 1); ui::label_colored(c, "Keyboard / Controller", ui::TEXT_LEFT, UI_MUTED);
        } else {
            ui::layout_row(c, ui::DYNAMIC, 22.0, widths);
            ui::label_colored(c, "Button", ui::TEXT_LEFT, UI_MUTED); ui::label_colored(c, "Keyboard", ui::TEXT_LEFT, UI_MUTED); ui::label_colored(c, "Controller", ui::TEXT_LEFT, UI_MUTED);
        }
        for i in 11 {
            if narrow { ui::layout_row_dynamic(c, 18.0, 1); ui::label(c, BUTTON_LABELS[i], ui::TEXT_LEFT); ui::layout_row_dynamic(c, 25.0, 2); }
            else { if i == 0 { ui::layout_row(c, ui::DYNAMIC, 25.0, widths); } ui::label(c, BUTTON_LABELS[i], ui::TEXT_LEFT); }
            if ui::button_label(c, if front_capture == i && !front_capture_pad { (if narrow { "Press key..." } else { "Press key... Esc cancels" }) } else { settings.keys[i].bytes[..settings.keys[i].len] }) { front_capture = i; front_capture_pad = false; }
            let pad_label: u8[>..] = if front_capture == i && front_capture_pad { "Press button..." } else { front_pad_label(settings.pads[i]) };
            if ui::button_label(c, pad_label) { front_capture = i; front_capture_pad = true; }
        }
        ui::group_end(c);
    }
    ui::layout_row_static(c, 26.0, 172, 1);
    if ui::button_label(c, "Reset Input Defaults") {
        for i in 11 { settings.keys[i] = app_text(DEFAULT_KEYS[i]); settings.pads[i] = DEFAULT_PADS[i]; }
        settings.rotate_input = true; front_capture = -1; settings_save();
    }
}
fn front_draw_recent(ww: f32, hh: f32) {
    let c = front_ui; let w = min(476.0, ww - 16.0); let h = min(480.0, hh - 64.0);
    front_prepare_dialog("Recent ROMs", ui::rect((ww - w) / 2.0, (hh - h) / 2.0, w, h), front_recent_reopen); front_recent_reopen = false;
    if ui::begin(c, "Recent ROMs", ui::rect((ww - w) / 2.0, (hh - h) / 2.0, w, h), front_content_window_flags(ui::WINDOW_BORDER | ui::WINDOW_TITLE | ui::WINDOW_MOVABLE | ui::WINDOW_CLOSABLE | ui::WINDOW_NO_SCROLLBAR)) {
        ui::layout_row_dynamic(c, max(h - 82.0, 40.0), 1);
        if ui::group_begin(c, "RecentList", 0) {
            // One taller row per ROM: last-frame thumbnail on the left,
            // file name beside it. Rows without a thumbnail yet (ROM
            // opened before thumbnails existed, or never left running)
            // show a plain placeholder box in the same place.
            ui::layout_row_dynamic(c, 54.0, 1);
            for i in settings.recent_count {
                let bounds = ui::widget_bounds(c);
                if ui::button_label(c, "") { front_open_path = str(settings.recent[i].bytes[..settings.recent[i].len]); front_action = FrontAction.LoadRom; front_close_recent(); }
                let thumb_box = ui::rect(bounds.x + 6.0, bounds.y + 3.0, 80.0, 48.0);
                if front_thumb_textures[i].id != 0 {
                    let tw = front_thumb_widths[i] as f32;
                    let th = front_thumb_heights[i] as f32;
                    let zoom = min(thumb_box.w / tw, thumb_box.h / th);
                    let draw_w = tw * zoom;
                    let draw_h = th * zoom;
                    let at = ui::rect(thumb_box.x + (thumb_box.w - draw_w) / 2.0, thumb_box.y + (thumb_box.h - draw_h) / 2.0, draw_w, draw_h);
                    ui::draw_image(c, at, ui::texture_image(front_thumb_textures[i]), ui::Color { 255, 255, 255, 255 });
                } else {
                    ui::fill_rect(c, thumb_box, 2.0, UI_TRACK);
                }
                let name = front_basename(settings.recent[i].bytes[..settings.recent[i].len]);
                let line_height = ui::info(ui::font(c)).height;
                ui::draw_text(c, ui::rect(bounds.x + 96.0, bounds.y + (bounds.h - line_height) / 2.0, max(bounds.w - 106.0, 10.0), line_height), name, ui::font(c), UI_CLEAR, UI_TEXT);
            }
            ui::group_end(c);
        }
        ui::layout_row_dynamic(c, 26.0, 2);
        // Delete thumbnails here, while the recent list still names
        // them; the ClearHistory action then empties the list itself.
        if ui::button_label(c, "Clear History") { front_thumbnails_clear(); front_action = FrontAction.ClearHistory; }
        if ui::button_label(c, "Close") { front_close_recent(); }
    }
    ui::end(c); if ui::window_is_hidden(c, "Recent ROMs") { front_close_recent(); }
}
fn front_draw_states(ww: f32, hh: f32) {
    let c = front_ui; let w = min(360.0, ww - 16.0); let h = min(354.0, hh - 64.0);
    let title: const u8[:] = if front_states_saving { "Save State" } else { "Load State" };
    front_prepare_dialog(title, ui::rect((ww - w) / 2.0, (hh - h) / 2.0, w, h), front_states_reopen); front_states_reopen = false;
    if ui::begin(c, title, ui::rect((ww - w) / 2.0, (hh - h) / 2.0, w, h), front_content_window_flags(ui::WINDOW_BORDER | ui::WINDOW_TITLE | ui::WINDOW_MOVABLE | ui::WINDOW_CLOSABLE | ui::WINDOW_NO_SCROLLBAR)) {
        ui::layout_row_dynamic(c, max(h - 82.0, 40.0), 1);
        if ui::group_begin(c, "StateSlots", 0) {
            // Two lines per slot (name, then save date) in a taller cell,
            // so the dialog keeps its width.
            ui::layout_row_dynamic(c, 40.0, 1);
            for slot in 1..FRONT_STATE_SLOTS + 1 {
                let exists = front_state_exists(slot);
                let date = front_state_date(slot);
                let disabled = !front_states_saving && !exists;
                if disabled { ui::widget_disable_begin(c); }
                let bounds = ui::widget_bounds(c);
                if ui::button_label(c, "") && (front_states_saving || exists) {
                    front_action = if front_states_saving { FrontAction.SaveStateSlot { value: slot } } else { FrontAction.LoadStateSlot { value: slot } };
                    front_close_states(true);
                }
                let line_height = ui::info(ui::font(c)).height;
                let top = bounds.y + max((bounds.h - 2.0 * line_height) / 2.0, 0.0);
                let name = str("Slot ", slot);
                let name_width = ui::text_width(ui::font(c), name);
                ui::draw_text(c, ui::rect(bounds.x + (bounds.w - name_width) / 2.0, top, name_width, line_height), name, ui::font(c), UI_CLEAR, if disabled { UI_MUTED } else { UI_TEXT });
                let detail: u8[>..] = if exists && date.len > 0 { copy(date) } else if exists { [] } else { str("(empty)") };
                if detail.len > 0 {
                    let detail_width = ui::text_width(ui::font(c), detail);
                    ui::draw_text(c, ui::rect(bounds.x + (bounds.w - detail_width) / 2.0, top + line_height, detail_width, line_height), detail, ui::font(c), UI_CLEAR, UI_MUTED);
                }
                if disabled { ui::widget_disable_end(c); }
            }
            ui::group_end(c);
        }
        ui::layout_row_dynamic(c, 26.0, 1);
        if ui::button_label(c, "Close") { front_close_states(true); }
    }
    ui::end(c); if ui::window_is_hidden(c, title) { front_close_states(true); }
}
fn front_version() -> const u8[:] {
    let v = embed_file("../VERSION"); var n = v.len;
    while n > 0 && (v[n - 1] == '\n' || v[n - 1] == '\r' || v[n - 1] == ' ') { n -= 1; }
    return v[..n];
}
fn front_draw_about(ww: f32, hh: f32) {
    let c = front_ui; let w = min(374.0, ww - 16.0); let h = min(244.0, hh - 64.0);
    front_prepare_dialog("About Gooswan", ui::rect((ww - w) / 2.0, (hh - h) / 2.0, w, h), front_about_reopen); front_about_reopen = false;
    if ui::begin(c, "About Gooswan", ui::rect((ww - w) / 2.0, (hh - h) / 2.0, w, h), front_content_window_flags(ui::WINDOW_BORDER | ui::WINDOW_TITLE | ui::WINDOW_MOVABLE | ui::WINDOW_CLOSABLE | ui::WINDOW_NO_SCROLLBAR)) {
        ui::layout_row_dynamic(c, 28.0, 1); ui::label(c, "Gooswan", ui::TEXT_CENTERED);
        ui::layout_row_dynamic(c, 22.0, 1); ui::label_colored(c, str("Version ", front_version()), ui::TEXT_CENTERED, UI_MUTED);
        ui::label(c, "WonderSwan / WonderSwan Color", ui::TEXT_CENTERED);
        ui::label_colored(c, "Goose / SDL3 / Nuklear", ui::TEXT_CENTERED, UI_MUTED);
        ui::label_colored(c, "Reference: Swanium", ui::TEXT_CENTERED, UI_MUTED);
        front_gap(8.0); ui::layout_row_dynamic(c, 26.0, 1); if ui::button_label(c, "Close") { front_close_about(); }
    }
    ui::end(c); if ui::window_is_hidden(c, "About Gooswan") { front_close_about(); }
}
fn front_do_action() {
    let action = front_action;
    front_action = FrontAction.None;
    // Wait until existing windows have consumed input before opening a dialog.
    match action {
        None => {},
        PickRom => front_pick_rom(),
        LoadRom => { let path = str(front_open_path); front_load(path); },
        ClearHistory => { settings.recent_count = 0; settings_clear_last_rom(); settings_save(); },
        SaveState => front_open_states(true),
        LoadState => front_open_states(false),
        SaveScreenshot => front_save_screenshot(),
        SaveStateSlot slot => front_save_state(slot.value),
        LoadStateSlot slot => front_load_state(slot.value),
        OpenSettings => front_open_settings(),
        OpenAbout => front_open_about(),
        OpenLink => link_open_dialog(),
        Quit => { front_running = false; },
        TogglePause => front_toggle_pause(),
        Reset => front_reset(),
        StartFresh => front_start_fresh(),
        ToggleFastForward => front_toggle_fast_forward(),
        StartBios => front_start_bios(),
        ToggleFullscreen => front_toggle_fullscreen(),
        OpenBiosDirectory => {
            let dir = config_path("bios");
            if !app_mkdirs(dir) || !host_open_directory(dir) { front_notify("Could not open BIOS directory"); }
        },
        CloseSettings => front_close_settings(),
        OpenRecent => front_open_recent(),
        Scale scale => front_set_scale(scale.value),
        Rotate rotation => front_set_rotation(rotation.value),
        Filter filter => { settings.filter = filter.value; settings_save(); },
    }
}
