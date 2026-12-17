/// Delivery status of an outgoing message. The only way to change a status
/// is [MessageStatusMachine.next]; impossible transitions are refused.
///
///   queued ──radioAccepted──▶ sent ──ack──▶ delivered
///     │                         │  └─relayed─▶ relayed ──ack──▶ delivered
///     └──────error─────────────┴──error──▶ failed ──retry──▶ queued
enum MessageStatus { queued, sent, relayed, delivered, failed, received }

enum MessageStatusEvent { radioAccepted, relayed, ack, error, retry }

class MessageStatusMachine {
  static const Map<MessageStatus, Map<MessageStatusEvent, MessageStatus>> table = {
    MessageStatus.queued: {
      MessageStatusEvent.radioAccepted: MessageStatus.sent,
      // The ACK may overtake the queue report on fast links.
      MessageStatusEvent.relayed: MessageStatus.relayed,
      MessageStatusEvent.ack: MessageStatus.delivered,
      MessageStatusEvent.error: MessageStatus.failed,
    },
    MessageStatus.sent: {
      MessageStatusEvent.relayed: MessageStatus.relayed,
      MessageStatusEvent.ack: MessageStatus.delivered,
      MessageStatusEvent.error: MessageStatus.failed,
    },
    MessageStatus.relayed: {
      MessageStatusEvent.ack: MessageStatus.delivered,
      // A late failure after a relay must not hide that a relay heard it.
    },
    MessageStatus.delivered: {},
    MessageStatus.failed: {
      MessageStatusEvent.retry: MessageStatus.queued,
    },
    MessageStatus.received: {},
  };

  /// Returns the next status, or null if the event is not allowed (the
  /// caller then keeps the current status).
  static MessageStatus? next(MessageStatus current, MessageStatusEvent event) =>
      table[current]?[event];
}
