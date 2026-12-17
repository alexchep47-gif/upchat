/// Radio connection state machine. This file is the only place where the
/// connection state changes; every other component asks it to transition.
///
///   disconnected ──connect──▶ connecting ──linkOpened──▶ configuring
///        ▲                        │                          │
///        │                     failed                  configComplete
///        │                        ▼                          ▼
///        └──────reset──────── failed ◀────linkLost────── ready
///                                                           │
///   any active state ──disconnect──▶ disconnecting ──closed─┘ (to disconnected)
enum RadioConnectionState { disconnected, connecting, configuring, ready, disconnecting, failed }

enum RadioConnectionEvent {
  connect,
  linkOpened,
  configComplete,
  linkLost,
  failed,
  disconnect,
  closed,
  reset,
}

class IllegalTransition implements Exception {
  IllegalTransition(this.from, this.event);
  final Object from;
  final Object event;
  @override
  String toString() => 'Transition refusée : $event depuis l’état $from';
}

class ConnectionMachine {
  ConnectionMachine([this._state = RadioConnectionState.disconnected]);

  static const Map<RadioConnectionState, Map<RadioConnectionEvent, RadioConnectionState>> table = {
    RadioConnectionState.disconnected: {
      RadioConnectionEvent.connect: RadioConnectionState.connecting,
    },
    RadioConnectionState.connecting: {
      RadioConnectionEvent.linkOpened: RadioConnectionState.configuring,
      RadioConnectionEvent.failed: RadioConnectionState.failed,
      RadioConnectionEvent.linkLost: RadioConnectionState.failed,
      RadioConnectionEvent.disconnect: RadioConnectionState.disconnecting,
    },
    RadioConnectionState.configuring: {
      RadioConnectionEvent.configComplete: RadioConnectionState.ready,
      RadioConnectionEvent.failed: RadioConnectionState.failed,
      RadioConnectionEvent.linkLost: RadioConnectionState.failed,
      RadioConnectionEvent.disconnect: RadioConnectionState.disconnecting,
    },
    RadioConnectionState.ready: {
      // A new config handshake (e.g. after the radio rebooted).
      RadioConnectionEvent.linkOpened: RadioConnectionState.configuring,
      RadioConnectionEvent.linkLost: RadioConnectionState.failed,
      RadioConnectionEvent.failed: RadioConnectionState.failed,
      RadioConnectionEvent.disconnect: RadioConnectionState.disconnecting,
    },
    RadioConnectionState.disconnecting: {
      RadioConnectionEvent.closed: RadioConnectionState.disconnected,
      // The link may report loss while we are closing it: still a clean end.
      RadioConnectionEvent.linkLost: RadioConnectionState.disconnected,
    },
    RadioConnectionState.failed: {
      RadioConnectionEvent.reset: RadioConnectionState.disconnected,
      RadioConnectionEvent.connect: RadioConnectionState.connecting,
      RadioConnectionEvent.disconnect: RadioConnectionState.disconnected,
    },
  };

  RadioConnectionState _state;
  RadioConnectionState get state => _state;

  bool can(RadioConnectionEvent event) => table[_state]?.containsKey(event) ?? false;

  /// Applies [event] or throws [IllegalTransition] leaving the state intact.
  RadioConnectionState fire(RadioConnectionEvent event) {
    final next = table[_state]?[event];
    if (next == null) throw IllegalTransition(_state, event);
    _state = next;
    return next;
  }

  bool get isActive =>
      _state == RadioConnectionState.connecting ||
      _state == RadioConnectionState.configuring ||
      _state == RadioConnectionState.ready;
}
