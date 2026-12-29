// udpvia HOST HOSTPORT FROM PHONE PHONEPORT: runs in the emulator for web.sh. Nothing outside can call the guest, so this calls
// out to HOST and passes whatever comes back on to PHONE, from the address FROM, and the answers the other way.
#include <arpa/inet.h>
#include <poll.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/socket.h>

static int between(const char *from, const char *to, const char *port) {
    struct sockaddr_in here = {.sin_family = AF_INET}, there = {.sin_family = AF_INET, .sin_port = htons(atoi(port))};
    int s = socket(AF_INET, SOCK_DGRAM, 0);
    if (s < 0 || inet_pton(AF_INET, from, &here.sin_addr) != 1 || inet_pton(AF_INET, to, &there.sin_addr) != 1 ||
        bind(s, (struct sockaddr *)&here, sizeof here) || connect(s, (struct sockaddr *)&there, sizeof there)) {
        perror("udpvia");
        exit(1);
    }
    return s;
}

int main(int n, char **a) {
    if (n != 6) return 2;
    struct pollfd both[2] = {{between("0.0.0.0", a[1], a[2]), POLLIN, 0}, {between(a[3], a[4], a[5]), POLLIN, 0}};
    static char packet[65536];
    for (;;) {
        send(both[0].fd, "", 0, 0); // so that HOST knows where we are
        if (poll(both, 2, 200) <= 0) continue;
        for (int i = 0; i < 2; i++) {
            if (!both[i].revents) continue;
            ssize_t size = recv(both[i].fd, packet, sizeof packet, 0); // an error is a phone that does not listen: go on
            if (size > 0) send(both[1 - i].fd, packet, size, 0);
        }
    }
}
