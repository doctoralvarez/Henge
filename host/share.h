#ifndef HENGEVM_SHARE_H
#define HENGEVM_SHARE_H

#include <stddef.h>

/* What the Mac and the device share: a folder and the clipboard (see share.c). The guest reaches this
   at HV_SHARE_ADDR, port 80, which the network hands to the Unix socket. Returns 0, or -1 if the socket
   can't be made. agent is the gzipped helper that runs inside macOS, served to the guest; it may be NULL. */
#define HV_SHARE_ADDR "10.0.2.4"
int hv_share_start(const char *folder, const char *socket_path, const char *agent);

/* The device's clipboard, for the guest to pick up. */
void hv_share_set_clipboard(const char *text);
/* 1 once the helper in macOS has taken the clipboard last set. */
int hv_share_clipboard_delivered(void);
/* What the guest last copied, once: a malloc'd string, or NULL if nothing is new. */
char *hv_share_take_clipboard(void);
/* The same for a picture, as a PNG file's bytes. hv_share_image_seen is -1 with a helper too old for pictures. */
void hv_share_set_image(const void *png, size_t len);
int hv_share_image_delivered(void);
void *hv_share_take_image(size_t *len);
long hv_share_image_seen(void);
/* Asks the helper for something ("shutdown", "xcode scan"...), and takes the next of its answers: a malloc'd JSON text, or
   NULL. hv_share_ask_seen is -1 with a helper too old for this. */
void hv_share_ask(const char *what);
char *hv_share_take_report(void);
long hv_share_ask_seen(void);
/* Seconds since the helper in macOS was last heard from, or -1 if it never has been. */
long hv_share_agent_seen(void);

#endif
