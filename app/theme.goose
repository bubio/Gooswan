// Compact Nuklear chrome and readable toggles, following UsaProject's
// docs/nuklear-reference.md. All dimensions are logical pixels.
var FRONT_MENU_HEIGHT: i64 = 26;
let FRONT_STATUS_HEIGHT: i64 = 24;
fn front_chrome_height() -> i64 { return FRONT_MENU_HEIGHT + FRONT_STATUS_HEIGHT; }
// Menu and status bar are shown only while the window can hold the video at x2 or larger.
fn front_chrome_scale_ok(scale: i64) -> bool { return scale >= 2; }
fn front_window_height(h: i64, scale: i64) -> i64 { return h * scale + (if front_chrome_scale_ok(scale) { front_chrome_height() } else { 0 }); }
fn front_chrome_visible() -> bool {
    let screen = gfx::screen_size(); let density = max(hostwindow_scale(), 1.0);
    let w, h = front_video_size();
    return screen.x / density >= 2.0 * w - 1.0 && screen.y / density >= 2.0 * h + front_chrome_height() - 1.0;
}
var UI_TEXT = ui::Color { 250, 251, 253, 255 };
var UI_MUTED = ui::Color { 178, 184, 193, 255 };
var UI_ACCENT = ui::Color { 70, 110, 160, 255 };
var UI_ACCENT_TEXT = ui::Color { 250, 251, 253, 255 };
let FRONT_ACCENTS: ui::Color[5] = [
    ui::Color { 6, 155, 240, 255 }, ui::Color { 255, 208, 41, 255 }, ui::Color { 255, 0, 0, 255 },
    ui::Color { 94, 125, 228, 255 }, ui::Color { 255, 90, 160, 255 },
];
var UI_BORDER = ui::Color { 65, 68, 74, 255 };
var UI_BG = ui::Color { 26, 27, 31, 255 };
var UI_BAR = ui::Color { 20, 21, 24, 255 };
var UI_HEADER = ui::Color { 17, 18, 21, 255 };
var UI_BUTTON = ui::Color { 38, 40, 45, 255 };
var UI_BUTTON_HOVER = ui::Color { 54, 59, 67, 255 };
var UI_MENU_HOVER = ui::Color { 58, 64, 74, 255 };
var UI_WELCOME = ui::Color { 19, 21, 25, 255 };
var UI_TRACK = ui::Color { 83, 88, 98, 255 };
var UI_SCROLL = ui::Color { 93, 98, 108, 255 };
var UI_CURSOR = ui::Color { 220, 220, 220, 255 };
var UI_CURSOR_HOVER = ui::Color { 255, 255, 255, 255 };
var front_theme_dark: bool = true;
var front_theme_next: f64  = 0.0;
// Settings: 0 = follow the OS, 1 = light, 2 = dark. Unknown OS theme means dark.
fn front_theme_is_dark() -> bool {
    if settings.theme == 1 { return false; }
    if settings.theme == 2 { return true; }
    return hostwindow_system_theme() != 1;
}
fn front_set_palette(dark: bool) {
    front_theme_dark = dark;
    UI_ACCENT = FRONT_ACCENTS[clamp(settings.accent, 0, 4)];
    // Bright accents (yellow, pink) need dark text on top.
    let luma = 0.299 * (UI_ACCENT.r) + 0.587 * (UI_ACCENT.g) + 0.114 * (UI_ACCENT.b);
    UI_ACCENT_TEXT = if luma > 150.0 { ui::Color { 24, 26, 30, 255 } } else { ui::Color { 250, 251, 253, 255 } };
    if dark {
        UI_TEXT = ui::Color { 250, 251, 253, 255 }; UI_MUTED = ui::Color { 178, 184, 193, 255 };
        UI_BORDER = ui::Color { 65, 68, 74, 255 }; UI_BG = ui::Color { 26, 27, 31, 255 };
        UI_BAR = ui::Color { 20, 21, 24, 255 }; UI_HEADER = ui::Color { 17, 18, 21, 255 };
        UI_BUTTON = ui::Color { 38, 40, 45, 255 }; UI_BUTTON_HOVER = ui::Color { 54, 59, 67, 255 };
        UI_MENU_HOVER = ui::Color { 58, 64, 74, 255 }; UI_WELCOME = ui::Color { 19, 21, 25, 255 };
        UI_TRACK = ui::Color { 83, 88, 98, 255 }; UI_SCROLL = ui::Color { 93, 98, 108, 255 };
        UI_CURSOR = ui::Color { 220, 220, 220, 255 }; UI_CURSOR_HOVER = ui::Color { 255, 255, 255, 255 };
    } else {
        UI_TEXT = ui::Color { 24, 26, 30, 255 }; UI_MUTED = ui::Color { 92, 99, 110, 255 };
        UI_BORDER = ui::Color { 190, 194, 202, 255 }; UI_BG = ui::Color { 244, 245, 247, 255 };
        UI_BAR = ui::Color { 232, 234, 238, 255 }; UI_HEADER = ui::Color { 224, 227, 232, 255 };
        UI_BUTTON = ui::Color { 226, 229, 234, 255 }; UI_BUTTON_HOVER = ui::Color { 208, 213, 221, 255 };
        UI_MENU_HOVER = ui::Color { 210, 216, 226, 255 }; UI_WELCOME = ui::Color { 238, 240, 243, 255 };
        UI_TRACK = ui::Color { 190, 195, 204, 255 }; UI_SCROLL = ui::Color { 160, 166, 176, 255 };
        UI_CURSOR = ui::Color { 60, 64, 72, 255 }; UI_CURSOR_HOVER = ui::Color { 20, 22, 26, 255 };
    }
}
let UI_CLEAR = ui::Color { 0, 0, 0, 0 };

fn front_apply_theme() {
    front_set_palette(front_theme_is_dark());
    var s = ui::style(front_ui);
    s.text.color = UI_TEXT;
    s.window.background = UI_BG;
    s.window.fixed_background = ui::style_item_color(s.window.background);
    s.window.border_color = UI_BORDER; s.window.group_border_color = UI_BORDER;
    s.window.menu_border_color = UI_BORDER;
    s.window.padding = float2 { 8.0, 6.0 };
    s.window.group_padding = float2 { 8.0, 6.0 };
    s.window.spacing = float2 { 4.0, 4.0 };
    s.window.header.normal = ui::style_item_color(UI_HEADER);
    s.window.header.hover = s.window.header.normal; s.window.header.active = s.window.header.normal;
    s.window.header.label_normal = UI_TEXT; s.window.header.label_hover = UI_TEXT; s.window.header.label_active = UI_TEXT;
    s.window.header.padding = float2 { 6.0, 4.0 };
    s.window.header.label_padding = float2 { 4.0, 2.0 };
    s.button.normal = ui::style_item_color(UI_BUTTON);
    s.button.hover = ui::style_item_color(UI_BUTTON_HOVER);
    s.button.active = ui::style_item_color(UI_ACCENT);
    s.button.text_normal = UI_TEXT; s.button.text_hover = UI_TEXT; s.button.text_active = UI_ACCENT_TEXT;
    s.button.border_color = UI_BORDER; s.button.rounding = 3.0;
    s.menu_button.text_normal = UI_TEXT; s.menu_button.text_hover = UI_TEXT; s.menu_button.text_active = UI_ACCENT_TEXT;
    s.menu_button.hover = ui::style_item_color(UI_MENU_HOVER);
    s.menu_button.active = ui::style_item_color(UI_ACCENT);
    s.selectable.text_normal = UI_TEXT; s.selectable.text_hover = UI_ACCENT_TEXT; s.selectable.text_pressed = UI_ACCENT_TEXT;
    s.selectable.hover = ui::style_item_color(UI_ACCENT);
    s.selectable.pressed = ui::style_item_color(UI_ACCENT);
    // Nuklear's default cursor is darker than its box, making a checked box
    // look like an empty hole. Use a bright cursor for both toggles.
    s.checkbox.text_normal = UI_TEXT; s.checkbox.text_hover = UI_TEXT; s.checkbox.text_active = UI_TEXT;
    s.checkbox.cursor_normal = ui::style_item_color(UI_ACCENT);
    s.checkbox.cursor_hover = ui::style_item_color(UI_ACCENT);
    s.option.text_normal = UI_TEXT; s.option.text_hover = UI_TEXT; s.option.text_active = UI_TEXT;
    s.option.cursor_normal = s.checkbox.cursor_normal; s.option.cursor_hover = s.checkbox.cursor_hover;
    s.checkbox.normal = ui::style_item_color(UI_BUTTON); s.checkbox.hover = ui::style_item_color(UI_BUTTON_HOVER);
    s.checkbox.active = s.checkbox.hover; s.checkbox.border_color = UI_BORDER;
    s.option.normal = s.checkbox.normal; s.option.hover = s.checkbox.hover;
    s.option.active = s.checkbox.hover; s.option.border_color = UI_BORDER;
    s.slider.bar_normal = UI_TRACK;
    s.scrollv.normal = ui::style_item_color(UI_BAR);
    s.slider.bar_filled = UI_ACCENT;
    s.slider.cursor_normal = ui::style_item_color(UI_TEXT);
    s.slider.cursor_hover = s.slider.cursor_normal; s.slider.cursor_active = s.slider.cursor_normal;
    s.slider.cursor_size = float2 { 10.0, 10.0 };
    s.scrollv.cursor_normal = ui::style_item_color(UI_SCROLL);
    ui::set_style(front_ui, s);
    ui::style_hide_cursor(front_ui);
    let chrome = front_menu_style().window;
    let height = front_menu_row_height() + 2.0 * chrome.padding.y + chrome.spacing.y;
    FRONT_MENU_HEIGHT = height as! i64;
    if FRONT_MENU_HEIGHT < height { FRONT_MENU_HEIGHT += 1; }
}
// Re-evaluate the OS theme about once a second while following the system.
fn front_theme_poll() {
    if settings.theme != 0 { return; }
    let now = gfx::time();
    if now < front_theme_next { return; }
    front_theme_next = now + 1.0;
    if front_theme_is_dark() != front_theme_dark { front_apply_theme(); }
}
fn front_gap(height: f32) { ui::layout_row_dynamic(front_ui, height, 1); ui::spacing(front_ui, 1); }
fn front_box(id: const u8[:], title: const u8[:], height: f32) -> bool {
    ui::layout_row_dynamic(front_ui, height, 1);
    return ui::group_begin_titled(front_ui, id, title, ui::WINDOW_BORDER | ui::WINDOW_TITLE | ui::WINDOW_NO_SCROLLBAR);
}
fn front_tab(label: const u8[:], active: bool) -> bool {
    let saved = ui::style(front_ui);
    if active { var selected = saved; selected.button.normal = ui::style_item_color(UI_ACCENT); selected.button.text_normal = UI_ACCENT_TEXT; selected.button.text_hover = UI_ACCENT_TEXT; ui::set_style(front_ui, selected); }
    let clicked = ui::button_label(front_ui, label);
    if active { ui::set_style(front_ui, saved); }
    return clicked;
}
