// Synthetic input driver for the cpui-nax X11 probe.
// Usage:
//   cbdrive click <window> <x> <y> <button>
//   cbdrive key   <window> <keysym-hex>
//   cbdrive resize <window> <w> <h>
#include <X11/Xlib.h>
#include <X11/keysym.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static void send_button(Display *d, Window win, int x, int y, int button) {
    XEvent ev;
    memset(&ev, 0, sizeof(ev));
    ev.xbutton.type = ButtonPress;
    ev.xbutton.display = d;
    ev.xbutton.window = win;
    ev.xbutton.root = RootWindow(d, DefaultScreen(d));
    ev.xbutton.subwindow = None;
    ev.xbutton.time = CurrentTime;
    ev.xbutton.x = x; ev.xbutton.y = y;
    ev.xbutton.x_root = x; ev.xbutton.y_root = y;
    ev.xbutton.state = 0;
    ev.xbutton.button = button;
    ev.xbutton.same_screen = True;
    XSendEvent(d, win, False, ButtonPressMask | ButtonReleaseMask, &ev);
    ev.xbutton.type = ButtonRelease;
    XSendEvent(d, win, False, ButtonPressMask | ButtonReleaseMask, &ev);
    XFlush(d);
    printf("cbdrive: click button=%d at %d,%d on %lu\n", button, x, y, win);
}

static void send_key(Display *d, Window win, KeySym ks) {
    KeyCode kc = XKeysymToKeycode(d, ks);
    XEvent ev;
    memset(&ev, 0, sizeof(ev));
    ev.xkey.type = KeyPress;
    ev.xkey.display = d;
    ev.xkey.window = win;
    ev.xkey.root = RootWindow(d, DefaultScreen(d));
    ev.xkey.subwindow = None;
    ev.xkey.time = CurrentTime;
    ev.xkey.x = 0; ev.xkey.y = 0;
    ev.xkey.x_root = 0; ev.xkey.y_root = 0;
    ev.xkey.state = 0;
    ev.xkey.keycode = kc;
    ev.xkey.same_screen = True;
    XSendEvent(d, win, False, KeyPressMask | KeyReleaseMask, &ev);
    ev.xkey.type = KeyRelease;
    XSendEvent(d, win, False, KeyPressMask | KeyReleaseMask, &ev);
    XFlush(d);
    printf("cbdrive: key keysym 0x%lx keycode %d on %lu\n",
           (unsigned long)ks, kc, win);
}

int main(int argc, char **argv) {
    if (argc < 3) {
        fprintf(stderr, "usage: cbdrive click <win> <x> <y> <button> | "
                        "key <win> <keysym-hex> | resize <win> <w> <h>\n", argv[0]);
        return 2;
    }
    Display *d = XOpenDisplay(NULL);
    if (!d) { fprintf(stderr, "no display\n"); return 1; }
    if (!strcmp(argv[1], "click") && argc == 6) {
        send_button(d, strtoul(argv[2], NULL, 10), atoi(argv[3]), atoi(argv[4]), atoi(argv[5]));
    } else if (!strcmp(argv[1], "key") && argc == 4) {
        send_key(d, strtoul(argv[2], NULL, 10), strtoul(argv[3], NULL, 16));
    } else if (!strcmp(argv[1], "resize") && argc == 5) {
        Window win = strtoul(argv[2], NULL, 10);
        XResizeWindow(d, win, atoi(argv[3]), atoi(argv[4]));
        XFlush(d);
        printf("cbdrive: resize %lu to %sx%s\n", win, argv[3], argv[4]);
    } else {
        fprintf(stderr, "bad args\n");
        return 2;
    }
    usleep(400000);
    XCloseDisplay(d);
    return 0;
}
