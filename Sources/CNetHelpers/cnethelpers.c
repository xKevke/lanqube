#include "cnethelpers.h"

#include <sys/types.h>
#include <sys/socket.h>
#include <sys/sysctl.h>
#include <sys/resource.h>
#include <sys/time.h>
#include <net/if.h>
#include <net/if_dl.h>
#include <net/route.h>
#include <netinet/in.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#define ROUNDUP(a) ((a) > 0 ? (1 + (((a) - 1) | (sizeof(uint32_t) - 1))) : sizeof(uint32_t))

int cn_arp_table(cn_arp_entry *out, int max) {
    int mib[6] = { CTL_NET, PF_ROUTE, 0, AF_INET, NET_RT_FLAGS, RTF_LLINFO };
    size_t needed = 0;
    if (sysctl(mib, 6, NULL, &needed, NULL, 0) < 0) return -1;
    if (needed == 0) return 0;
    needed += needed / 4;
    char *buf = malloc(needed);
    if (!buf) return -1;
    if (sysctl(mib, 6, buf, &needed, NULL, 0) < 0) { free(buf); return -1; }

    int n = 0;
    char *lim = buf + needed;
    for (char *next = buf; next < lim && n < max; ) {
        struct rt_msghdr *rtm = (struct rt_msghdr *)next;
        if (rtm->rtm_msglen == 0) break;
        next += rtm->rtm_msglen;

        struct sockaddr_in *sin = (struct sockaddr_in *)(rtm + 1);
        struct sockaddr_dl *sdl = (struct sockaddr_dl *)((char *)sin + ROUNDUP(sin->sin_len));
        if (sin->sin_family != AF_INET || sdl->sdl_family != AF_LINK) continue;
        if (sdl->sdl_alen != 6) continue;

        cn_arp_entry *e = &out[n++];
        e->ip = sin->sin_addr.s_addr;
        memcpy(e->mac, LLADDR(sdl), 6);
        e->expire = (int32_t)rtm->rtm_rmx.rmx_expire;
        e->ifindex = sdl->sdl_index;
    }
    free(buf);
    return n;
}

int64_t cn_now_seconds(void) {
    // rmx_expire is expressed in calendar time on macOS (see arp.c)
    struct timeval tv;
    gettimeofday(&tv, NULL);
    return (int64_t)tv.tv_sec;
}

int64_t cn_raise_fd_limit(int64_t wanted) {
    struct rlimit rl;
    if (getrlimit(RLIMIT_NOFILE, &rl) != 0) return -1;
    rlim_t target = (rlim_t)wanted;
    if (rl.rlim_max != RLIM_INFINITY && target > rl.rlim_max) target = rl.rlim_max;
    if (target > rl.rlim_cur) {
        rl.rlim_cur = target;
        setrlimit(RLIMIT_NOFILE, &rl);
        getrlimit(RLIMIT_NOFILE, &rl);
    }
    return (int64_t)rl.rlim_cur;
}
