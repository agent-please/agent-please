export type SignalingRole = 'desktop' | 'controller';

export type SignalingAttachment = {
  userId: string;
  deviceId: string;
  role: SignalingRole;
  name: string;
  hostname: string;
};

export type RoutedSignalingMessage = {
  type: 'signal' | 'agent.command' | 'agent.event';
  payload: Record<string, unknown>;
  targetDeviceId: string | null;
  targetRole: SignalingRole;
};

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value);
}

export function routeSignalingMessage(
  value: unknown,
  senderRole: SignalingRole
): RoutedSignalingMessage | null {
  if (!isRecord(value)) return null;
  const type = value.type;
  if (
    type !== 'signal' &&
    type !== 'agent.command' &&
    type !== 'agent.event'
  ) {
    return null;
  }
  if (type === 'agent.command' && senderRole !== 'controller') return null;
  if (type === 'agent.event' && senderRole !== 'desktop') return null;
  if (!isRecord(value.payload)) return null;
  if (type === 'signal') {
    const kind = value.payload.kind;
    if (kind !== 'offer' && kind !== 'answer' && kind !== 'ice') return null;
    if (
      (kind === 'offer' || kind === 'answer') &&
      typeof value.payload.sdp !== 'string'
    ) {
      return null;
    }
    if (kind === 'ice' && typeof value.payload.candidate !== 'string') {
      return null;
    }
  }
  return {
    type,
    payload: value.payload,
    targetDeviceId:
      typeof value.to === 'string' &&
      value.to.length > 0 &&
      value.to.length <= 128
        ? value.to
        : null,
    targetRole: senderRole === 'desktop' ? 'controller' : 'desktop'
  };
}

export function shouldDeliverSignalingMessage(
  recipient: Pick<SignalingAttachment, 'deviceId' | 'role'>,
  routed: RoutedSignalingMessage
): boolean {
  return routed.targetDeviceId !== null
    ? recipient.deviceId === routed.targetDeviceId
    : recipient.role === routed.targetRole;
}
