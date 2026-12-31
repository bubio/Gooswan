#include <stdbool.h>
#include <sys/stat.h>
#include <time.h>
#ifdef _WIN32
#include <windows.h>
#include <wchar.h>
#endif
#include "hostpath.h"

extern bool SDL_OpenURL(const char *);
extern const char *SDL_GetUserFolder(int folder);

int64_t host_copy_config_dir(hs_out out, const char *base, const char *suffix) {
    if (!base || !*base) return 0;
    size_t base_len = strlen(base);
    size_t suffix_len = strlen(suffix);
    char *path = malloc(base_len + suffix_len + 1);
    if (!path) return 0;
    memcpy(path, base, base_len);
    memcpy(path + base_len, suffix, suffix_len + 1);
    int64_t result = hs_copy(out, path);
    free(path);
    return result;
}

/* The user's Pictures folder via SDL (Known Folder on Windows, XDG on
   Linux), with a gooswan subfolder. SDL owns the returned string; it
   must not be freed. Returns 0 when SDL cannot provide the folder. */
int64_t hostpictures_dir(hs_out out) {
    const char *pictures = SDL_GetUserFolder(5); /* SDL_FOLDER_PICTURES */
    if (!pictures || !*pictures) return 0;
    size_t len = strlen(pictures);
    while (len > 1 && (pictures[len - 1] == '/' || pictures[len - 1] == '\\')) len--;
    char *base = malloc(len + 1);
    if (!base) return 0;
    memcpy(base, pictures, len);
    base[len] = '\0';
    int64_t result = host_copy_config_dir(out, base, "/gooswan");
    free(base);
    return result;
}

/* Use one save slot for CLI-relative and file-picker paths. */
int64_t host_absolute_path(hs_in input, hs_out out) {
    char *path = hs_string(input);
    if (!path) return 0;

    char *absolute = host_resolve_path(path);
    int64_t result = hs_copy(out, absolute);
    free(absolute);
    free(path);
    return result;
}

/* Local modification time as "YYYY-MM-DD HH:MM", or 0 when unavailable. */
int64_t host_file_mtime(hs_in input, hs_out out) {
    char *path = hs_string(input);
    if (!path) return 0;
    time_t mtime = 0;
    bool ok = false;
#ifdef _WIN32
    int length = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, path, -1, NULL, 0);
    wchar_t *wide = length > 0 ? malloc((size_t)length * sizeof(*wide)) : NULL;
    if (wide && MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, path, -1, wide, length)) {
        struct _stat64 st;
        if (_wstat64(wide, &st) == 0) { mtime = st.st_mtime; ok = true; }
    }
    free(wide);
#else
    struct stat st;
    if (stat(path, &st) == 0) { mtime = st.st_mtime; ok = true; }
#endif
    free(path);
    if (!ok) return 0;
    struct tm *local = localtime(&mtime);
    if (!local) return 0;
    char text[32];
    if (strftime(text, sizeof(text), "%Y-%m-%d %H:%M", local) == 0) return 0;
    return hs_copy(out, text);
}

/* Local time as "YYYYMMDD-HHMMSS" for screenshot file names. */
int64_t host_timestamp(hs_out out) {
    time_t now = time(NULL);
    struct tm *local = localtime(&now);
    if (!local) return 0;
    char text[32];
    if (strftime(text, sizeof(text), "%Y%m%d-%H%M%S", local) == 0) return 0;
    return hs_copy(out, text);
}

bool host_open_directory(hs_in path) {
    /* Percent-encode UTF-8 bytes so #, spaces and non-ASCII paths work. */
    static const char hex[] = "0123456789ABCDEF";
    if (path.len < 0 || path.len > 16384) return false;
    size_t prefix_len = strlen(host_file_url_prefix);
    char *url = malloc(prefix_len + (size_t)path.len * 3 + 1);
    if (!url) return false;
    memcpy(url, host_file_url_prefix, prefix_len);
    size_t j = prefix_len;
    for (int64_t i = 0; i < path.len; ++i) {
        unsigned char c = path.data[i];
        if (c == host_path_separator) c = '/';
        if ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
            (c >= '0' && c <= '9') || c == '/' || c == ':' || c == '-' || c == '_' || c == '.') {
            url[j++] = (char)c;
        } else {
            url[j++] = '%';
            url[j++] = hex[c >> 4];
            url[j++] = hex[c & 15];
        }
    }
    url[j] = 0;
    bool ok = SDL_OpenURL(url);
    free(url);
    return ok;
}
