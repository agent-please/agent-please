import { describe, expect, test } from 'vitest';
import {
  routeSignalingMessage,
  shouldDeliverSignalingMessage
} from './signaling.js';

describe('signaling routes', () => {
  test('accepts controller commands for a specific desktop', () => {
    const routed = routeSignalingMessage(
      {
        type: 'agent.command',
        to: 'desktop-1',
        payload: { type: 'command', command: { kind: 'ping' } }
      },
      'controller'
    );
    expect(routed).toMatchObject({
      type: 'agent.command',
      targetDeviceId: 'desktop-1',
      targetRole: 'desktop'
    });
    expect(
      shouldDeliverSignalingMessage(
        { deviceId: 'desktop-1', role: 'desktop' },
        routed!
      )
    ).toBe(true);
    expect(
      shouldDeliverSignalingMessage(
        { deviceId: 'desktop-2', role: 'desktop' },
        routed!
      )
    ).toBe(false);
  });

  test('accepts desktop events for all controllers', () => {
    const routed = routeSignalingMessage(
      {
        type: 'agent.event',
        payload: { type: 'event', sequence: 1, event: 'pong' }
      },
      'desktop'
    );
    expect(routed?.targetRole).toBe('controller');
    expect(
      shouldDeliverSignalingMessage(
        { deviceId: 'phone', role: 'controller' },
        routed!
      )
    ).toBe(true);
  });

  test('rejects commands from desktops and events from controllers', () => {
    expect(
      routeSignalingMessage(
        { type: 'agent.command', payload: {} },
        'desktop'
      )
    ).toBeNull();
    expect(
      routeSignalingMessage(
        { type: 'agent.event', payload: {} },
        'controller'
      )
    ).toBeNull();
  });

  test('preserves legacy WebRTC signal validation', () => {
    expect(
      routeSignalingMessage(
        { type: 'signal', payload: { kind: 'offer', sdp: 'v=0' } },
        'desktop'
      )
    ).not.toBeNull();
    expect(
      routeSignalingMessage(
        { type: 'signal', payload: { kind: 'offer' } },
        'desktop'
      )
    ).toBeNull();
  });
});
