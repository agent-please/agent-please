import { describe, expect, test } from 'vitest';
import { parseLiveCapabilities } from './protocolMachine.js';

describe('parseLiveCapabilities', () => {
  test('parses known capabilities and ignores unknown values', () => {
    expect(parseLiveCapabilities('computer_use, unknown')).toEqual([
      'computer_use'
    ]);
    expect(parseLiveCapabilities('computer_use')).toEqual(['computer_use']);
  });

  test('returns no capabilities when the header is absent', () => {
    expect(parseLiveCapabilities(null)).toEqual([]);
    expect(parseLiveCapabilities('')).toEqual([]);
  });
});