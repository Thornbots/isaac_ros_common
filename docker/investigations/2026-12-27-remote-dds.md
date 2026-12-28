# Reliable remote DDS payloads (2026-12-27)

See the [supported limit](../README.md#remote-dds-payload-limit) for application guidance.

## Fragmentation and reliable repair

The default UDP transport can put a 60 kB sample in one datagram. At a
1,280-byte IPv4 MTU, that takes about 48 IP fragments. If one is lost, IP
can't hand the datagram to DDS, so reliable repair must send it again. A
300 kB sample is already split by DDS, but its full-sized RTPS fragments
can still be fragmented by IP. Reducing `maxMessageSize` to 1,200 bytes
avoids that second layer, but can leave hundreds of UDP datagrams per
sample and doesn't pace them. The cross-site trial still tripped its
packet-rate cutoff at 1,200 bytes. An interface whitelist was also not
reliable. Multiple advertised routes can add traffic but aren't needed to
reproduce delayed or missing samples.

On the Mac mini, two isolated Jazzy containers (Fast DDS 2.14.6) shared only a
1,280-byte MTU veth pair. Both sent 60,000-byte reliable payloads at 1 Hz
and 300,000-byte payloads at 0.5 Hz for six seconds. The
[`dds_link_probe.py`](../../../scripts/dds_link_probe.py) checked sequence,
stamp and body. Counts below combine both directions at the 13-to-15-second
probe deadline. The impaired cases used `netem delay 30ms loss 2%` in each
direction, with a 1 Gbit/s rate unless noted.

| Link and transport | 60 kB received | 300 kB received | Largest delivered latency |
| --- | ---: | ---: | ---: |
| Clean, default UDP | 12/12 | 6/6 | 1.5 ms |
| 30 ms delay, 2% packet loss, default UDP | 12/12 | 4/6 | 5.12 s |
| Same impairment, 1,200-byte UDP messages | 11/12 | 6/6 | 1.13 s |
| Same impairment, default UDP best-effort | 5/12 | 0/6 | 38.6 ms |
| Same loss and delay, default UDP at 2 Mbit/s | 0/12 | 0/6 | — |

Linux counted 4,814 outgoing IP fragments in the lossy default UDP trial,
but none with 1,200-byte UDP messages. The smaller datagrams still produced
906 UDP receive-buffer errors across both containers in that run. An 8 kB
reliable control also missed the deadline on the deliberately impaired
link; the supported limit does not guarantee delivery under sustained loss.

## Repeat trials

The follow-up turned off veth segmentation and receive offloads and removed
the `netem` rate setting. Each row pools 10 runs with the same 30 ms
one-way delay and payloads, with the probe set to run for 13 seconds. The pass
bar was set before testing: at 0.2% loss all 180 planned samples must
arrive within 2 seconds, and aggregate traffic must not exceed 2,000
packets/s. Rates use the sum of both directions at one veth endpoint;
the peak is the largest sampled one-second rate (sampled every 100 ms).
Latency percentiles use delivered samples only.

| Transport | Loss | Delivered / published¹ | p50 / p95 / max (ms) | Mean / peak packets/s | IP fragments / UDP buffer errors |
| --- | ---: | ---: | ---: | ---: | ---: |
| Default UDP | 0.2% | 134/161 | 36 / 2,255 / 4,424 | 269 / 1,554 | 29,936 / 0 |
| Default UDP | 2% | 86/170 | 1,458 / 5,113 / 6,185 | 385 / 2,130 | 47,922 / 0 |
| 1,200-byte UDP | 0.2% | 180/180 | 34 / 257 / 2,181 | 292 / 1,568 | 0 / 0 |
| 1,200-byte UDP | 2% | 177/180 | 106 / 335 / 2,111 | 294 / 1,459 | 0 / 0 |
| 1,200-byte UDP, larger receive buffer | 0.2% | 180/180 | 33 / 120 / 1,113 | 265 / 1,116 | 0 / 0 |
| 1,200-byte UDP, larger receive buffer | 2% | 177/180 | 109 / 1,108 / 2,190 | 262 / 1,092 | 0 / 0 |
| TCPv4, one initiator | 0.2% | 76/104 | 362 / 1,508 / 1,578 | 88 / 796 | 0 / 0 |
| TCPv4, one initiator | 2% | 47/104 | 523 / 2,748 / 5,726 | 75 / 500 | 0 / 0 |

¹ TCP counts use publication attempts and receive callbacks, including
trials whose probe never returned a final result. The wrapper sent SIGTERM
after 15 seconds and SIGKILL after a further two seconds if necessary.

Only the larger-buffer UDP variant passed.
It set `receiveBufferSize` to 4,194,304 bytes; Linux exposed 425,984
effective bytes per unicast receive socket, up from 212,992 in the control.
None of the repeat UDP trials had receive-buffer errors, so these trials
do not show that the larger buffer alone prevented the delays. In a
same-container control, a stock and a larger-buffer participant discovered
each other in under 300 ms and exchanged all 18 large samples. Shared-memory
segments were present and the packet capture carried only 63 kB of UDP
payload, versus 2.52 MB of application data.

## TCP discovery and outage

The repeat TCPv4 configuration used the [Fast DDS client/server setup](
https://fast-dds.docs.eprosima.com/en/2.14.x/fastdds/transport/tcp/tcp.html#enabling-tcp-transport):
one fixed listener (physical and discovery port 7512), its address in the
client's initial peers, and TCP only on both ends. A no-loss run at 30 ms
one-way delay delivered all 18 large samples. Socket counters confirmed
payload data on TCP at a 1,280-byte path MTU. With loss, even the low-loss
case failed to deliver all planned samples. In two outage runs, the link
dropped all packets for 10 seconds, then resumed at 2% loss. Neither
received another application sample before the 40-second hard cutoff.

TCP-only doesn't preserve UDP discovery or shared memory for participants
that opt into it. The attempted hybrid configurations didn't qualify:
fixed TCP peers alongside loopback UDP and SHM exchanged no application
data, and a built-in `LARGE_DATA` pilot with UDP discovery found the peer
and opened TCP sockets but stalled even without injected loss. Those
results don't rule out other TCP configurations.

## Deployment decision

The isolated tests reproduced the loss and delay, not the full cross-site
peak packet rate. Cross-site confirmation of the candidate was blocked
because Docker access on `littlearch` was denied. No relay or other host
was substituted. The 8,000-byte limit stays in place; no profile,
discovery, or shared-memory defaults changed.
