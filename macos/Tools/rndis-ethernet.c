/* Developer harness: connect the peer of a temporary macOS feth pair to
 * the Samsung USB modem. Only frames sourced by the test client go to USB. */
#include "rndis-usb.h"
#include <net/if.h>
#include <net/bpf.h>
#include <pcap/pcap.h>
#include <signal.h>
#include <stdlib.h>
#include <stdio.h>
#include <sys/ioctl.h>

#include <arpa/inet.h>
#include <arpa/nameser.h>
#include <resolv.h>
#include <unistd.h>

/* Ask the DHCP-supplied resolver for an A record through the chosen USB
 * interface. Connecting this UDP socket also checks the reply's source. */
static bool resolve_test_host(const char *interface, const char *lease, const char *server, char address[INET_ADDRSTRLEN]) {
    unsigned index = if_nametoindex(interface);
    struct sockaddr_in local = {.sin_family = AF_INET}, remote = {.sin_family = AF_INET, .sin_port = htons(53)};
    if (!index || inet_pton(AF_INET, lease, &local.sin_addr) != 1 ||
        inet_pton(AF_INET, server, &remote.sin_addr) != 1) {
        fprintf(stderr, "Invalid interface, lease or DNS address: %s %s %s\n", interface, lease, server);
        return false;
    }
    int fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
    if (fd < 0) { perror("Create DNS socket"); return false; }
    bool ok = false;
    struct timeval timeout = {.tv_sec = 5};
    if (setsockopt(fd, IPPROTO_IP, IP_BOUND_IF, &index, sizeof(index)) ||
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof(timeout)) ||
        bind(fd, (struct sockaddr *)&local, sizeof(local)) || connect(fd, (struct sockaddr *)&remote, sizeof(remote))) {
        perror("Bind DNS query to USB");
        goto done;
    }
    uint8_t query[] = {0,0,1,0,0,1,0,0,0,0,0,0,7,'e','x','a','m','p','l','e',3,'c','o','m',0,0,1,0,1};
    arc4random_buf(query, 2);
    uint8_t reply[4096];
    for (int attempt = 0; attempt < 2; attempt++) {
        if (send(fd, query, sizeof(query), 0) != sizeof(query)) { perror("Send DNS query"); break; }
        ssize_t used = recv(fd, reply, sizeof(reply), 0);
        if (used < 0) { perror("Receive DNS reply"); continue; }
        if (used < 12 || memcmp(query, reply, 2)) { fprintf(stderr, "Unexpected DNS response.\n"); continue; }
        ns_msg message;
        if (ns_initparse(reply, (int)used, &message) || !ns_msg_getflag(message, ns_f_qr) ||
            ns_msg_getflag(message, ns_f_tc) || ns_msg_getflag(message, ns_f_rcode) != ns_r_noerror) {
            fprintf(stderr, "DNS server returned flags 0x%02x%02x (%zd bytes).\n", reply[2], reply[3], used);
            continue;
        }
        for (int i = 0; i < ns_msg_count(message, ns_s_an); i++) {
            ns_rr record;
            if (ns_parserr(&message, ns_s_an, i, &record)) break;
            if (ns_rr_class(record) == ns_c_in && ns_rr_type(record) == ns_t_a && ns_rr_rdlen(record) == 4) {
                if (inet_ntop(AF_INET, ns_rr_rdata(record), address, INET_ADDRSTRLEN)) {
                    ok = true;
                    break;
                }
            }
        }
        if (ok) break;
    }
done:
    if (!ok) fprintf(stderr, "No IPv4 answer from %s on %s.\n", server, interface);
    close(fd);
    return ok;
}

static volatile sig_atomic_t stopping;
static void stop(int signo) { (void)signo; stopping = 1; }

static bool print_mac(struct modem *m, const uint8_t mac[6], uint32_t limit, void *arg) {
    (void)m; (void)limit; (void)arg;
    for (int i = 0; i < 6; i++) printf("%s%02x", i ? ":" : "", mac[i]);
    puts("");
    return true;
}

static bool pump(struct modem *m, const uint8_t mac[6], uint32_t max_out, void *context) {
    char error[PCAP_ERRBUF_SIZE], filter[64];
    const char *peer = context;
    pcap_t *eth = pcap_create(peer, error);
    if (!eth) { fprintf(stderr, "%s\n", error); return false; }
    bool ok = false;
    snprintf(filter, sizeof(filter), "ether src %02x:%02x:%02x:%02x:%02x:%02x",
             mac[0], mac[1], mac[2], mac[3], mac[4], mac[5]);
    if (pcap_set_snaplen(eth, RNDIS_BUFFER_SIZE) || pcap_set_immediate_mode(eth, 1) ||
        pcap_set_promisc(eth, 1) || pcap_activate(eth) < 0 ||
        pcap_datalink(eth) != DLT_EN10MB || pcap_setnonblock(eth, 1, error)) goto done;
    struct bpf_program program;
    if (pcap_compile(eth, &program, filter, 1, PCAP_NETMASK_UNKNOWN)) goto done;
    int result = pcap_setfilter(eth, &program);
    pcap_freecode(&program);
    if (result) goto done;
    unsigned complete = 1;
    if (ioctl(pcap_fileno(eth), BIOCSHDRCMPLT, &complete) < 0) { perror("BIOCSHDRCMPLT"); goto done; }

    uint8_t packet[RNDIS_BUFFER_SIZE];
    unsigned long tx = 0, rx = 0;
    while (!stopping) {
        for (int i = 0; i < 16; i++) {
            struct pcap_pkthdr *header;
            const uint8_t *frame;
            int captured = pcap_next_ex(eth, &header, &frame);
            if (captured < 0) goto done;
            if (!captured) break;
            if (header->caplen != header->len) continue;
            size_t n = rndis_encode_packet(packet, sizeof(packet), frame, header->len);
            if (!n || n > max_out) continue;
            int sent;
            int status = libusb_bulk_transfer(m->usb, m->bulk_out, packet, (int)n, &sent, CONTROL_TIMEOUT);
            if (!usb_ok("USB transmit", status) || sent != (int)n) goto done;
            tx++;
        }
        int used = 0;
        int status = libusb_bulk_transfer(m->usb, m->bulk_in, packet, sizeof(packet), &used, 10);
        if (status != LIBUSB_ERROR_TIMEOUT && !usb_ok("USB receive", status)) goto done;
        size_t offset = 0;
        while (offset < (size_t)used) {
            const uint8_t *frame;
            size_t length;
            size_t n = rndis_decode_packet(packet + offset, (size_t)used - offset, &frame, &length);
            if (!n) break; /* Some devices append USB transfer padding. */
            if (pcap_inject(eth, frame, length) != (int)length) goto done;
            rx++;
            offset += n;
        }
    }
    fprintf(stderr, "Ethernet frames over USB: %lu sent, %lu received.\n", tx, rx);
    ok = true;
done:
    if (!ok && *pcap_geterr(eth)) fprintf(stderr, "BPF: %s\n", pcap_geterr(eth));
    pcap_close(eth);
    return ok;
}

int main(int argc, char **argv) {
    if (argc == 5 && !strcmp(argv[1], "--check")) {
        char address[INET_ADDRSTRLEN], resolve[64], interface[IFNAMSIZ + 4];
        if (!resolve_test_host(argv[2], argv[3], argv[4], address)) return 1;
        printf("DNS through %s resolved example.com to %s.\n", argv[2], address);
        fflush(stdout);
        snprintf(resolve, sizeof(resolve), "example.com:443:%s", address);
        snprintf(interface, sizeof(interface), "if!%s", argv[2]);
        execl("/usr/bin/curl", "curl", "-q", "--ipv4", "--noproxy", "*", "--interface", interface,
              "--resolve", resolve, "--fail", "--silent", "--show-error", "--max-time", "20",
              "--output", "/dev/null", "--write-out", "HTTPS %{http_code} from %{local_ip} to %{remote_ip}\n",
              "https://example.com/", (char *)NULL);
        perror("Execute curl");
        return 1;
    }
    if (argc == 2 && !strcmp(argv[1], "--mac")) return rndis_with_modem(9, print_mac, NULL) ? 0 : 1;
    if (argc != 2 || strncmp(argv[1], "feth", 4) || !argv[1][4] ||
        strspn(argv[1] + 4, "0123456789") != strlen(argv[1] + 4) || !if_nametoindex(argv[1])) {
        fprintf(stderr, "Usage: rndis-ethernet --mac | fethN\n");
        return 2;
    }
    signal(SIGINT, stop);
    signal(SIGTERM, stop);
    return rndis_with_modem(0x0d, pump, argv[1]) ? 0 : 1; /* directed, all multicast, broadcast */
}
