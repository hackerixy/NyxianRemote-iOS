#define _DEFAULT_SOURCE 1
#include <stdio.h>
#include <string.h>
#include <strings.h>
#include <stdlib.h>
#include <stdint.h>
#include <unistd.h>
#include <errno.h>
#include <time.h>

#include <sys/types.h>
#include <sys/socket.h>
#include <sys/select.h>
#include <netinet/in.h>
#include <arpa/inet.h>
#include <ifaddrs.h>
#include <net/if.h>

#define PS5_DISCOVERY_PORT 9302
#define DISCOVERY_TIMEOUT 3

static char discovery_result[2048];

static void copy_header(
    const char *response,
    const char *header,
    char *output,
    size_t output_size
) {
    output[0] = '\0';

    const char *p = response;

    while ((p = strstr(p, "\n")) != NULL) {
        p++;

        if (strncasecmp(p, header, strlen(header)) == 0) {
            p += strlen(header);

            while (*p == ' ' || *p == '\t')
                p++;

            size_t i = 0;

            while (*p && *p != '\r' && *p != '\n'
                   && i < output_size - 1) {
                output[i++] = *p++;
            }

            output[i] = '\0';
            return;
        }
    }
}

const char *bridge_test_status(void) {
    return "Native C Bridge Working";
}

const char *nyxian_discover_ps5(void) {
    memset(discovery_result, 0, sizeof(discovery_result));

    int sock = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);

    if (sock < 0) {
        return "ERROR: Could not create UDP socket";
    }

    int broadcast = 1;

    if (setsockopt(
        sock,
        SOL_SOCKET,
        SO_BROADCAST,
        &broadcast,
        sizeof(broadcast)
    ) < 0) {
        close(sock);
        return "ERROR: Broadcast unavailable";
    }

    struct sockaddr_in local = {0};
    local.sin_family = AF_INET;
    local.sin_addr.s_addr = htonl(INADDR_ANY);
    local.sin_port = htons(0);

    if (bind(sock, (struct sockaddr *)&local, sizeof(local)) < 0) {
        close(sock);
        return "ERROR: UDP bind failed";
    }

    const char request[] =
        "SRCH * HTTP/1.1\n"
        "device-discovery-protocol-version:00030010\n";

    struct ifaddrs *interfaces = NULL;

    if (getifaddrs(&interfaces) != 0) {
        close(sock);
        return "ERROR: Cannot inspect network interfaces";
    }

    for (struct ifaddrs *it = interfaces; it; it = it->ifa_next) {
        if (!it->ifa_addr ||
            it->ifa_addr->sa_family != AF_INET ||
            !(it->ifa_flags & IFF_UP) ||
            !(it->ifa_flags & IFF_BROADCAST) ||
            !it->ifa_broadaddr) {
            continue;
        }

        struct sockaddr_in destination = {0};
        destination.sin_family = AF_INET;
        destination.sin_port = htons(PS5_DISCOVERY_PORT);
        destination.sin_addr =
            ((struct sockaddr_in *)it->ifa_broadaddr)->sin_addr;

        sendto(
            sock,
            request,
            sizeof(request),
            0,
            (struct sockaddr *)&destination,
            sizeof(destination)
        );
    }

    freeifaddrs(interfaces);

    time_t start = time(NULL);

    while (time(NULL) - start < DISCOVERY_TIMEOUT) {
        fd_set readfds;
        FD_ZERO(&readfds);
        FD_SET(sock, &readfds);

        struct timeval timeout;
        timeout.tv_sec = 0;
        timeout.tv_usec = 250000;

        int ready = select(sock + 1, &readfds, NULL, NULL, &timeout);

        if (ready <= 0)
            continue;

        char response[1024] = {0};
        struct sockaddr_in sender = {0};
        socklen_t sender_len = sizeof(sender);

        ssize_t received = recvfrom(
            sock,
            response,
            sizeof(response) - 1,
            0,
            (struct sockaddr *)&sender,
            &sender_len
        );

        if (received <= 0)
            continue;

        response[received] = '\0';

        if (strncmp(response, "HTTP/1.1 ", 9) != 0)
            continue;

        char host_name[128];
        char host_id[128];
        char system_version[64];

        copy_header(response, "host-name:", host_name, sizeof(host_name));
        copy_header(response, "host-id:", host_id, sizeof(host_id));
        copy_header(response, "system-version:", system_version,
                    sizeof(system_version));

        if (!host_id[0])
            continue;

        char ip[INET_ADDRSTRLEN];

        if (!inet_ntop(AF_INET, &sender.sin_addr, ip, sizeof(ip)))
            continue;

        snprintf(
            discovery_result,
            sizeof(discovery_result),
            "FOUND\nIP=%s\nNAME=%s\nHOST_ID=%s\nSYSTEM=%s",
            ip,
            host_name[0] ? host_name : "PlayStation 5",
            host_id,
            system_version
        );

        close(sock);
        return discovery_result;
    }

    close(sock);
    return "NO_CONSOLE_FOUND";
}
