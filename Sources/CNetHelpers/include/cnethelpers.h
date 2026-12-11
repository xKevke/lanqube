#ifndef CNETHELPERS_H
#define CNETHELPERS_H

#include <stdint.h>

typedef struct {
    uint32_t ip;        // network byte order
    uint8_t  mac[6];
    int32_t  expire;    // rmx_expire (uptime seconds, 0 = permanent)
    uint16_t ifindex;
} cn_arp_entry;

/// Dumps the kernel ARP cache. Returns number of entries written, or -1.
int cn_arp_table(cn_arp_entry *out, int max);

/// Current value of the clock used for ARP expiry (calendar seconds).
int64_t cn_now_seconds(void);

/// Raise the open-file soft limit. Returns the new limit.
int64_t cn_raise_fd_limit(int64_t wanted);

#endif
