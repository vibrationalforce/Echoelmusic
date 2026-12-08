#include <ableton/Link.hpp>
#include <ifaddrs.h>
#include <net/if.h>
#include <arpa/inet.h>
#include <chrono>
#include <cmath>
#include <iostream>
#include <iomanip>
#include <stdexcept>
#include <string>
#include <thread>

using namespace std::chrono_literals;
using Monotonic = std::chrono::steady_clock;

// Never enable Link on an interface connected to other devices.
void requireLoopbackOnly() {
  ifaddrs* first = nullptr;
  if (getifaddrs(&first) != 0) throw std::runtime_error("getifaddrs failed");
  bool loopbackIPv4 = false;
  bool otherInterface = false;
  for (auto p = first; p; p = p->ifa_next) {
    if ((p->ifa_flags & IFF_LOOPBACK) == 0) otherInterface = true;
    if (!p->ifa_addr || p->ifa_addr->sa_family != AF_INET) continue;
    auto ip = reinterpret_cast<const sockaddr_in*>(p->ifa_addr);
    if ((p->ifa_flags & IFF_RUNNING) && ntohl(ip->sin_addr.s_addr) == INADDR_LOOPBACK)
      loopbackIPv4 = true;
  }
  freeifaddrs(first);
  if (otherInterface || !loopbackIPv4)
    throw std::runtime_error("Requires a running 127.0.0.1 and no other network interface");
}

template <typename Predicate>
long long observe(const char* label, Predicate observed, std::chrono::seconds limit = 8s) {
  const auto start = Monotonic::now();
  while (!observed()) {
    if (Monotonic::now() - start >= limit) throw std::runtime_error(label);
    std::this_thread::sleep_for(10ms);
  }
  return std::chrono::duration_cast<std::chrono::milliseconds>(Monotonic::now() - start).count();
}

long long transferTempo(ableton::Link& sender, ableton::Link& receiver, double bpm) {
  auto state = sender.captureAppSessionState();
  state.setTempo(bpm, sender.clock().micros());
  sender.commitAppSessionState(state);
  return observe("Peer missed a tempo change", [&] {
    return std::abs(receiver.captureAppSessionState().tempo() - bpm) < 0.001;
  });
}

long long transferTransport(ableton::Link& sender, ableton::Link& receiver, bool playing) {
  if (receiver.captureAppSessionState().isPlaying() == playing)
    throw std::runtime_error("Receiver already had the requested transport state");
  auto state = sender.captureAppSessionState();
  state.setIsPlaying(playing, sender.clock().micros());
  sender.commitAppSessionState(state);
  return observe("Peer missed a transport change", [&] {
    return receiver.captureAppSessionState().isPlaying() == playing;
  });
}

// Launch this mode once per operating-system process. Only the sending process receives
// a modifying command. The observing process answers read-only snapshots of its own SDK.
int processPeer() {
  using Micros = std::chrono::microseconds;
  ableton::Link link(120.0);
  link.enableStartStopSync(true);
  link.enable(true);
  std::string command;
  while (std::cin >> command) {
    if (command == "quit") return 0;
    if (command == "snapshot") {
      long long requested;
      if (!(std::cin >> requested)) return 2;
      const auto time = requested == 0 ? link.clock().micros() : Micros(requested);
      const auto state = link.captureAppSessionState();
      std::cout << std::setprecision(15) << "{\"peers\":" << link.numPeers()
                << ",\"playing\":" << (state.isPlaying() ? "true" : "false")
                << ",\"bpm\":" << state.tempo() << ",\"stamp_us\":" << time.count()
                << ",\"phase\":" << state.phaseAtTime(time, 4) << "}" << std::endl;
      continue;
    }
    auto state = link.captureAppSessionState();
    if (command == "tempo") {
      double bpm;
      if (!(std::cin >> bpm)) return 2;
      state.setTempo(bpm, link.clock().micros());
    } else if (command == "start" || command == "stop") {
      state.setIsPlaying(command == "start", link.clock().micros());
    } else {
      return 2;
    }
    link.commitAppSessionState(state);
    std::cout << "{\"committed\":true}" << std::endl;
  }
  return 0;
}

int main(int argc, char** argv) {
  try {
    requireLoopbackOnly();
    if (argc == 2 && std::string(argv[1]) == "--process-peer") return processPeer();
    if (argc != 3) throw std::runtime_error("Expected two BPM values from the exported MIDI");
    const double initial = std::stod(argv[1]), changed = std::stod(argv[2]);
    if (initial != 150 || changed != 100) throw std::runtime_error("Unexpected MIDI fixture");
    ableton::Link a(120.0), b(120.0);
    a.enableStartStopSync(true);
    b.enableStartStopSync(true);
    a.enable(true);
    if (a.numPeers() != 0 || b.numPeers() != 0) throw std::runtime_error("Expected isolated nodes");
    b.enable(true);
    const auto discovery = observe("The two SDK nodes did not discover one another", [&] {
      return a.numPeers() == 1 && b.numPeers() == 1;
    }, 25s);
    const auto tempoAB = transferTempo(a, b, initial);
    const auto startAB = transferTransport(a, b, true);
    const auto stopBA = transferTransport(b, a, false);
    const auto tempoBA = transferTempo(b, a, changed);
    const auto startBA = transferTransport(b, a, true);
    const auto stopAB = transferTransport(a, b, false);
    double phaseError = 0;
    observe("Peer phases did not align within 0.03 beats", [&] {
      const auto stamp = a.clock().micros();
      phaseError = std::abs(std::remainder(a.captureAppSessionState().phaseAtTime(stamp, 4)
                           - b.captureAppSessionState().phaseAtTime(stamp, 4), 4.0));
      return phaseError < 0.03;
    });
    if (a.numPeers() != 1 || b.numPeers() != 1) throw std::runtime_error("Lost a peer");
    std::cout << "{\"peers_observed_by_a\":" << a.numPeers() << ",\"peers_observed_by_b\":" << b.numPeers()
              << ",\"discovery_ms\":" << discovery << ",\"tempo_a_to_b_bpm\":" << initial
              << ",\"tempo_a_to_b_ms\":" << tempoAB << ",\"tempo_b_to_a_bpm\":" << changed
              << ",\"tempo_b_to_a_ms\":" << tempoBA << ",\"start_a_to_b_ms\":" << startAB
              << ",\"stop_b_to_a_ms\":" << stopBA << ",\"start_b_to_a_ms\":" << startBA
              << ",\"stop_a_to_b_ms\":" << stopAB << ",\"phase_error_beats\":" << phaseError
              << ",\"sdk_instances\":2,\"processes\":1,\"interface\":\"lo\"}\n";
  } catch (const std::exception& e) {
    std::cerr << e.what() << '\n';
    return 1;
  }
}
