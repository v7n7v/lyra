// CLyraWinUI: Win32 + DirectComposition + Direct3D 11 + Direct2D 1.1 + DirectWrite host layer.
// Plain C interface (implemented in C++). No Windows headers are needed to consume it. All geometry is
// in DIPs (1/96 inch); the window's scale factor is dpi / 96.
#ifndef LWUI_H
#define LWUI_H

#include <stdint.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct LWGfx LWGfx;
typedef struct LWWindow LWWindow;
typedef struct LWBitmap LWBitmap;
typedef struct LWGradient LWGradient;
typedef struct LWPath LWPath;
typedef struct LWText LWText;
typedef struct LWEdit LWEdit;

// ---- process ----
// Per-monitor DPI v2 awareness, COM init. Safe to call repeatedly.
void lw_init(void);

// ---- graphics device (D3D11 + D2D 1.1 device context + DirectWrite) ----
// force_warp != 0 skips the hardware adapter (used by tests). Returns NULL on failure.
LWGfx *lw_gfx_create(int force_warp);
void lw_gfx_destroy(LWGfx *g);
int lw_gfx_is_warp(LWGfx *g);
// Incremented every time the device is recreated after device loss; device-dependent resources
// (bitmaps) from an older epoch are invalid.
uint64_t lw_gfx_epoch(LWGfx *g);
// Runs the device-lost recovery path (recreate devices and every window's swap chain). Returns 1 on success.
int lw_gfx_simulate_device_loss(LWGfx *g);

// ---- events ----
enum {
    LW_EV_MOUSE_DOWN = 1, LW_EV_MOUSE_UP, LW_EV_MOUSE_MOVE, LW_EV_MOUSE_WHEEL, LW_EV_MOUSE_LEAVE,
    LW_EV_KEY_DOWN, LW_EV_KEY_UP, LW_EV_CHAR,
    LW_EV_RESIZE, LW_EV_DPI, LW_EV_FOCUS, LW_EV_BLUR, LW_EV_CLOSE, LW_EV_FRAME, LW_EV_DEVICE_RESET,
    LW_EV_EDIT_CHANGED, LW_EV_EDIT_COMMIT, LW_EV_EDIT_CANCEL, LW_EV_EDIT_TAB, LW_EV_EDIT_FOCUS, LW_EV_EDIT_BLUR,
    LW_EV_MOUSE_CANCEL,
    // Drag and drop onto the window (after lw_window_enable_drop): DROP_OVER carries x,y while a drag is over the
    // window, DROP_LEAVE when it leaves, DROP the payload in `text` (button 1: file paths separated by \n, 0: text).
    LW_EV_DROP_OVER, LW_EV_DROP_LEAVE, LW_EV_DROP,
    // The session is ending (logoff / shutdown / restart; WM_ENDSESSION). Handle it synchronously: the process is
    // terminated as soon as the message returns.
    LW_EV_END_SESSION
};
enum { LW_MOD_SHIFT = 1, LW_MOD_CTRL = 2, LW_MOD_ALT = 4, LW_MOD_META = 8 };
enum { LW_BTN_LEFT = 0, LW_BTN_RIGHT = 1, LW_BTN_MIDDLE = 2 };

typedef struct LWEvent {
    int type;
    float x, y;          // pointer position in DIPs; for RESIZE: width, height in DIPs
    float dx, dy;        // wheel delta in notches (positive dy = wheel away from the user)
    int button;          // LW_BTN_*
    int clicks;          // 1 or 2 (double click)
    uint32_t modifiers;  // LW_MOD_*
    uint32_t keycode;    // Windows virtual-key code
    uint32_t character;  // Unicode scalar for LW_EV_CHAR
    int is_repeat;
    float scale;         // dpi / 96, set for RESIZE and DPI
    LWEdit *edit;        // non-NULL for LW_EV_EDIT_*
    const char *text;    // UTF-8, valid only during the callback (LW_EV_DROP)
} LWEvent;

// Return value: for LW_EV_CLOSE, non-zero vetoes the close. Otherwise ignored.
typedef int (*LWEventCallback)(void *user, LWWindow *window, const LWEvent *event);

// ---- windows ----
LWWindow *lw_window_create(LWGfx *g, const char *title_utf8, float width_dip, float height_dip,
                           LWEventCallback cb, void *user);
void lw_window_destroy(LWWindow *w);
void lw_window_show(LWWindow *w);
void lw_window_set_title(LWWindow *w, const char *title_utf8);
void lw_window_size(LWWindow *w, float *width_dip, float *height_dip);
float lw_window_scale(LWWindow *w);
void *lw_window_hwnd(LWWindow *w);
void lw_window_close(LWWindow *w);
void lw_window_focus(LWWindow *w);
// Smallest client size the user can drag the window to, in DIPs (0 = no limit).
void lw_window_set_min_size(LWWindow *w, float width_dip, float height_dip);
// Accept dropped files and text (OLE drop target). Events: LW_EV_DROP_OVER / LW_EV_DROP_LEAVE / LW_EV_DROP.
void lw_window_enable_drop(LWWindow *w);
int lw_window_drop_enabled(LWWindow *w);
// Test hook: drives the window's registered drop target with a synthetic drop (files: newline-separated paths).
int lw_window_debug_drop(LWWindow *w, int files, const char *payload_utf8, float x_dip, float y_dip);
// F11: borderless fullscreen on the current monitor, and back.
void lw_window_toggle_fullscreen(LWWindow *w);
// Posts a left click (down + up) to the window's message queue at a DIP position, as if the user clicked there.
void lw_window_post_click(LWWindow *w, float x_dip, float y_dip);   // move keyboard focus to the main window (away from an EDIT)
// Ask the run loop to deliver LW_EV_FRAME on the next display refresh (paced by the swap chain's
// frame-latency waitable object). When nothing requests a frame, the loop sleeps and no frame is drawn.
void lw_window_request_frame(LWWindow *w);
enum { LW_CURSOR_ARROW, LW_CURSOR_IBEAM, LW_CURSOR_HAND, LW_CURSOR_SIZE_NS, LW_CURSOR_SIZE_WE,
       LW_CURSOR_SIZE_ALL, LW_CURSOR_NO, LW_CURSOR_CROSS };
void lw_window_set_cursor(LWWindow *w, int cursor);
// Captures the window's screen rectangle (what the desktop compositor shows, including the native
// EDIT child windows) to a PNG. Returns 1 on success.
int lw_window_capture_screen_png(LWWindow *w, const char *path_utf8);

// Frame drawing. begin returns 0 if the window cannot be drawn right now (minimised, device lost).
// Between begin and end the drawing API below targets the window's back buffer.
int lw_window_begin_frame(LWWindow *w);
// Presents. Returns 1 on success. Handles device loss internally (LW_EV_DEVICE_RESET is delivered).
int lw_window_end_frame(LWWindow *w);

// A windowed-subsystem process has no console. When launched from a shell with its standard streams not redirected,
// attach to the parent's console and reopen stdout/stderr so printed output (self-check prints) still shows there.
void lw_attach_parent_console(void);

// ---- run loop ----
typedef struct LWLoopHooks {
    void *user;
    void (*drain_main_queue)(void *user);   // Swift: drain DispatchQueue.main and run RunLoop.main work that is due
    void *main_queue_handle;                // HANDLE that is signalled when the main queue has work (may be NULL)
    // Milliseconds until RunLoop.main's next timer fires (0 = due now, < 0 = no timer pending). The loop never
    // sleeps past it, so Timers scheduled on the main run loop fire on time without busy-waiting. May be NULL.
    int (*next_wake_ms)(void *user);
} LWLoopHooks;
// Runs until lw_loop_quit() or the last window closes.
void lw_loop_run(const LWLoopHooks *hooks);
// One iteration for tests/embedding: process pending messages, drain the main queue, wait up to
// timeout_ms for work. Returns 0 once quit has been requested.
int lw_loop_pump(const LWLoopHooks *hooks, int timeout_ms);
void lw_loop_quit(void);

// ---- native EDIT control (single line) ----
LWEdit *lw_edit_create(LWWindow *w);
void lw_edit_destroy(LWEdit *e);
void lw_edit_set_frame(LWEdit *e, float x, float y, float width, float height);   // DIPs
void lw_edit_set_font(LWEdit *e, const char *family_utf8, float size_dip);
void lw_edit_set_colors(LWEdit *e, uint32_t fg_rgb, uint32_t bg_rgb);              // 0xRRGGBB
void lw_edit_set_text(LWEdit *e, const char *utf8);
char *lw_edit_get_text(LWEdit *e);                                                 // free with lw_free
void lw_edit_set_visible(LWEdit *e, int visible);
void lw_edit_focus(LWEdit *e);
void lw_edit_select_all(LWEdit *e);
void lw_edit_set_password(LWEdit *e, int on);

// ---- clipboard ----
char *lw_clipboard_get_text(void);                                                 // free with lw_free
int lw_clipboard_set_text(const char *utf8);
void lw_free(void *p);

// The system file / folder picker (IFileOpenDialog), modal. Returns absolute UTF-8 paths joined by newline (free with lw_free),
// or NULL when cancelled. `owner_hwnd` may be NULL.
char *lw_dialog_open(void *owner_hwnd, int folders, int multiple, const char *title_utf8);

// ---- drawing (current frame / bitmap target; coordinates in DIPs) ----
LWGradient *lw_gradient_create(const float *stops_pos_rgba, int count);            // pos,r,g,b,a per stop
void lw_gradient_destroy(LWGradient *g);

void lw_set_brush_solid(LWGfx *g, float r, float gg, float b, float a);
void lw_set_brush_linear(LWGfx *g, LWGradient *grad, float x0, float y0, float x1, float y1);
void lw_set_brush_radial(LWGfx *g, LWGradient *grad, float cx, float cy, float rx, float ry);

void lw_clear(LWGfx *g, float r, float gg, float b, float a);
void lw_fill_rect(LWGfx *g, float x, float y, float w, float h);
void lw_stroke_rect(LWGfx *g, float x, float y, float w, float h, float width);
void lw_fill_rrect(LWGfx *g, float x, float y, float w, float h, float rx, float ry);
void lw_stroke_rrect(LWGfx *g, float x, float y, float w, float h, float rx, float ry, float width);
void lw_fill_ellipse(LWGfx *g, float cx, float cy, float rx, float ry);
void lw_stroke_ellipse(LWGfx *g, float cx, float cy, float rx, float ry, float width);
void lw_line(LWGfx *g, float x0, float y0, float x1, float y1, float width, int round_caps);

// Paths. ops: 0 move(x,y) 1 line(x,y) 2 cubic(c1x,c1y,c2x,c2y,x,y) 3 close 4 quad(cx,cy,x,y)
// 5 arc(x,y,rx,ry,rotation_deg,sweep_clockwise,large_arc)
LWPath *lw_path_create(LWGfx *g, const uint8_t *ops, int op_count, const float *pts, int pt_count);
void lw_path_destroy(LWPath *p);
void lw_fill_path(LWGfx *g, LWPath *p, float tx, float ty);
void lw_stroke_path(LWGfx *g, LWPath *p, float tx, float ty, float width, int round_joins);

void lw_push_clip_rect(LWGfx *g, float x, float y, float w, float h);
void lw_push_clip_rect_aliased(LWGfx *g, float x, float y, float w, float h);   // hard edge (cache region repaint)
void lw_push_clip_rrect(LWGfx *g, float x, float y, float w, float h, float rx, float ry);
void lw_pop_clip(LWGfx *g);                                                       // pops the most recent clip
void lw_push_opacity(LWGfx *g, float opacity);
void lw_pop_opacity(LWGfx *g);

// ---- text (DirectWrite layouts; create once, draw many) ----
// align: 0 leading, 1 centre, 2 trailing. max_width/max_height 0 = unbounded. wrap 0 = single line.
// ellipsis != 0 trims with "..." when max_width is exceeded (requires wrap == 0).
LWText *lw_text_create(LWGfx *g, const char *utf8, const char *family, float size, int weight, int italic,
                       int align, float max_width, float max_height, float letter_spacing, int wrap, int ellipsis);
int lw_font_family_exists(LWGfx *g, const char *family_utf8);                      // installed system font family?
void lw_text_destroy(LWText *t);
void lw_text_metrics(LWText *t, float *width, float *height, float *baseline);
void lw_draw_text(LWGfx *g, LWText *t, float x, float y);                         // uses the current brush

// ---- bitmaps (GPU render targets; the cached-layer backing store) ----
LWBitmap *lw_bitmap_create(LWGfx *g, float width_dip, float height_dip, float scale);
void lw_bitmap_destroy(LWBitmap *b);
int lw_bitmap_valid(LWBitmap *b);                                                  // still usable after device loss?
int lw_bitmap_begin(LWBitmap *b, int clear, float r, float gg, float bl, float a);
int lw_bitmap_end(LWBitmap *b);
void lw_draw_bitmap(LWGfx *g, LWBitmap *b, float x, float y, float opacity);
void lw_draw_bitmap_scaled(LWGfx *g, LWBitmap *b, float x, float y, float w, float h, float opacity);
void lw_fill_corners_from_backdrop(LWGfx *g, LWBitmap *backdrop, float x, float y, float wx, float wy, float w, float h, float radius);   // rounds a square-drawn rect from the window snapshot
void lw_bitmap_pixel_size(LWBitmap *b, int *w, int *h);
// Reads back premultiplied BGRA pixels. stride in bytes (>= 4*w). Returns 1 on success.
int lw_bitmap_read_pixels(LWBitmap *b, uint8_t *dst, int stride);
int lw_bitmap_save_png(LWBitmap *b, const char *path_utf8);
// Decodes an image held in memory (PNG/JPEG/...) via WIC into a GPU bitmap. NULL on failure.
LWBitmap *lw_bitmap_load_memory(LWGfx *g, const uint8_t *bytes, size_t length, float scale);
// Decodes an image file (PNG/JPEG/...) via WIC into a GPU bitmap. NULL on failure.
// Thread-safe (no GPU state): decodes an encoded image (WIC) and scales it to fill a size x size square (centre crop),
// writing premultiplied BGRA to `out_bgra` (size*size*4 bytes). Returns 1 on success. For thumbnails decoded off the main thread.
int lw_decode_thumbnail(const uint8_t *bytes, size_t length, int size, uint8_t *out_bgra);
// Same, keeping the aspect ratio: decodes and (only when larger) scales so the longer edge is at most `max_edge`.
// Premultiplied BGRA in a malloc'd buffer (free with lw_free) with its size in *w / *h. Returns NULL on failure.
uint8_t *lw_decode_image(const uint8_t *bytes, size_t length, int max_edge, int *w, int *h);
LWBitmap *lw_bitmap_load_file(LWGfx *g, const char *path_utf8, float scale);
// Uploads premultiplied 8-bit pixels (rgba != 0: R,G,B,A order, swizzled to the GPU's BGRA on copy; else BGRA). NULL on failure.
LWBitmap *lw_bitmap_create_from_pixels(LWGfx *g, const uint8_t *pixels, int width, int height, int stride, float scale, int rgba);

// Frame-timing helpers
double lw_time_seconds(void);          // QueryPerformanceCounter based
double lw_process_cpu_seconds(void);   // user + kernel time of this process
double lw_thread_cpu_seconds(void);    // CPU time of the calling thread (QueryThreadCycleTime, calibrated)
// LYRA_FRAME_PROFILE=1 diagnostics: per-section main-thread wall / CPU time, printed to stderr at exit.
int lw_prof_enabled(void);
void lw_prof_reset(void);
void lw_prof_add(const char *name, double wall_seconds, double cpu_seconds);
void lw_prof_add2(const char *name, double wall_seconds, double cpu_seconds, uint64_t extra);
uint64_t lw_prof_primitives(void);   // running total of D2D draw calls issued
void lw_prof_print(void);
void lw_prof_note_cpu(void);
void lw_prof_set_wait(int waiting);   // the main thread is (not) parked in the loop wait; lets the sampler skip idle samples

#ifdef __cplusplus
}
#endif
#endif
