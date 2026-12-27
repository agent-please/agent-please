import {
  assign,
  createActor,
  enqueueActions,
  fromCallback,
  setup
} from 'xstate';
import type { ActorRefFrom, SnapshotFrom } from 'xstate';
import type { Readable } from 'svelte/store';
import {
  FEEDBACK_TOOL_DESCRIPTION,
  FEEDBACK_TOOL_NAME,
  FEEDBACK_TOOL_PARAMETERS,
  type FeedbackToolResponse
} from './feedbackTool.js';
import {
  ManagedConversationStore,
  type ConversationMessage,
  type ConversationRecord,
  type ConversationRole,
  type ConversationStore,
  type ConversationSummary
} from './ConversationStorageMachine.js';

export {
  ManagedConversationStore,
  type ConversationMessage,
  type ConversationRecord,
  type ConversationStore,
  type ConversationSummary
};

export const liveConversationContextKey =
  'agent-please:live-conversation';

export type LiveConversationCoordinatorController = {
  actor: ActorRefFrom<typeof liveConversationCoordinatorMachine>;
  snapshot: Readable<
    SnapshotFrom<typeof liveConversationCoordinatorMachine>
  >;
};

export const LIVE_PROVIDERS = [
  'vertex-gemini',
  'amazon-nova-sonic',
  'azure-gpt-live'
] as const;

export type LiveProvider = (typeof LIVE_PROVIDERS)[number];

export interface LiveAwsCredentials {
  accessKeyId: string;
  secretAccessKey: string;
  sessionToken: string;
  expiresAt: string;
}

export type LiveTransport =
  | { type: 'relay.websocket'; url: string }
  | {
      type: 'aws.websocket';
      region: string;
      modelId: string;
      systemInstructions?: string;
      credentials: LiveAwsCredentials;
    }
  | { type: 'webrtc'; sdpAnswer: string };

export interface LiveSessionRequest {
  sdpOffer?: string;
  excludedProviders?: LiveProvider[];
  context?: string;
}

export interface LiveSessionResponse {
  sessionId: string;
  provider: LiveProvider;
  transport: LiveTransport;
}

export interface LiveError {
  code: string;
  message: string;
  retryable: boolean;
}

export interface LiveSessionRequestedRequest {
  type: 'live.session.requested';
  payload: LiveSessionRequest;
}

export interface LiveSessionCreatedResponse {
  type: 'live.session.created';
  payload: LiveSessionResponse;
}

export interface LiveSessionFailedResponse {
  type: 'live.session.failed';
  payload: {
    error: LiveError;
  };
}

export type LiveTranscriptRole = ConversationRole;

export interface LiveTranscriptEntry {
  id: string;
  role: LiveTranscriptRole;
  text: string;
}

export function conversationTitle(
  transcripts: LiveTranscriptEntry[]
): string {
  const firstUserMessage = transcripts.find(
    (entry) => entry.role === 'user' && entry.text.trim().length > 0
  );
  const title = firstUserMessage?.text.trim() ?? 'Conversation';
  return title.length > 60 ? `${title.slice(0, 57)}…` : title;
}

export function conversationContextText(
  conversation: ConversationRecord
): string {
  const messages = conversation.messages
    .filter((message) => message.role !== 'tool')
    .slice(-20)
    .map(
      (message) =>
        `${message.role === 'user' ? 'User' : 'Agent P'}: ${message.text}`
    )
    .join('\n');
  const context = `Continue from this earlier conversation. Do not acknowledge or repeat this context unless the user asks; wait for the user's next message.\n\n${messages}`;
  return context.length > 12_000 ? context.slice(-12_000) : context;
}

export function conversationRecordFromContext(
  context: LiveConversationContext,
  transcripts: LiveTranscriptEntry[]
): ConversationRecord | null {
  const conversationIdentifier = context.conversationIdentifier ?? context.sessionId;
  if (!conversationIdentifier) {
    return null;
  }
  const now = context.ports.now();
  const startedAt = context.conversationStartedAt ?? now;
  return {
    id: conversationIdentifier,
    userId: context.userId,
    title: conversationTitle(transcripts),
    provider: context.provider,
    createdAt: startedAt,
    updatedAt: now,
    messageCount: transcripts.length,
    messages: transcripts.map((entry) => ({
      id: entry.id,
      role: entry.role,
      text: entry.text,
      timestamp: now
    }))
  };
}

export type LiveToolCall = {
  name: string;
  callId: string;
  contentId?: string;
  arguments: Record<string, unknown>;
};

export type LiveToolResponse = {
  name: string;
  callId: string;
  contentId?: string;
  response: Record<string, unknown>;
};

export type LiveTransportEvent =
  | { type: 'opened' }
  | { type: 'message'; payload: Uint8Array }
  | { type: 'audio-started' }
  | { type: 'tool-call'; call: LiveToolCall }
  | { type: 'closed'; reason: string | null }
  | {
      type: 'failed';
      message: string | null;
      statusCode: number | null;
    };

export type LiveVisualSource = 'screen' | 'camera';

export type CameraFacingMode = 'user' | 'environment';

export type LiveConversationActorCommand =
  | { type: 'requestPermission' }
  | { type: 'sendToolResponse'; response: LiveToolResponse }
  | { type: 'sendText'; text: string }
  | {
      type: 'createSession';
      excludedProviders: LiveProvider[];
      context?: string;
    }
  | {
      type: 'connectTransport';
      session: LiveSessionResponse;
    }
  | { type: 'startMicrophone' }
  | { type: 'sendAudio'; audio: Uint8Array }
  | { type: 'playAudio'; audio: Uint8Array }
  | { type: 'interrupt' }
  | { type: 'setMuted'; muted: boolean }
  | { type: 'syncMediaSession'; status: string; muted: boolean }
  | { type: 'startScreenCapture' }
  | { type: 'startCameraCapture' }
  | { type: 'switchCamera' }
  | { type: 'stopVisualCapture' };

export type LiveConversationEvent =
  | { type: 'conversation.start'; context?: string }
  | { type: 'conversation.resume' }
  | { type: 'conversation.muteToggled' }
  | { type: 'conversation.interrupt' }
  | { type: 'conversation.end' }
  | { type: 'visual.screenStartRequested' }
  | { type: 'visual.cameraStartRequested' }
  | { type: 'visual.switchCameraRequested' }
  | { type: 'visual.stopRequested' }
  | {
      type: 'visual.started';
      source: LiveVisualSource;
      stream: MediaStream;
      facingMode: CameraFacingMode;
    }
  | { type: 'visual.stopped' }
  | { type: 'visual.failed'; message: string }
  | { type: 'permission.granted' }
  | { type: 'permission.denied'; message: string }
  | {
      type: 'session.created';
      session: LiveSessionResponse;
    }
  | {
      type: 'session.failed';
      error: LiveError;
      provider: LiveProvider | null;
    }
  | { type: 'transport.opened' }
  | { type: 'transport.message'; payload: Uint8Array }
  | { type: 'transport.audioStarted' }
  | { type: 'tool.responseSubmitted'; response: LiveToolResponse }
  | { type: 'folder.shared'; shareIdentifier: string }
  | { type: 'transport.toolCall'; call: LiveToolCall }
  | { type: 'tool.callHandled' }
  | { type: 'transport.closed'; reason: string | null }
  | {
      type: 'transport.failed';
      message: string | null;
      statusCode: number | null;
    }
  | { type: 'microphone.audio'; audio: Uint8Array }
  | { type: 'microphone.failed'; message: string }
  | { type: 'playback.failed'; message: string }
  | { type: 'playback.drained' }
  | { type: 'transport.audio'; audio: Uint8Array }
  | {
      type: 'transport.transcript';
      role: LiveTranscriptRole;
      text: string;
      append?: boolean;
      appendWithSpace?: boolean;
    }
  | { type: 'transport.turnComplete' }
  | { type: 'transport.sessionEnded'; reason: string }
  | { type: 'transport.error'; error: LiveError };

export interface LiveConversationInput {
  userId: string;
  ports: LiveConversationPorts;
  initialContext?: string;
  savedConversation?: ConversationRecord;
}

export interface LiveConversationContext {
  userId: string;
  ports: LiveConversationPorts;
  conversationActor: ActorRefFrom<
    ReturnType<typeof createLiveConversationActor>
  > | null;
  session: LiveSessionResponse | null;
  provider: LiveProvider | null;
  sessionId: string | null;
  transport: LiveTransport | null;
  error: LiveError | null;
  transcripts: LiveTranscriptEntry[];
  excludedProviders: LiveProvider[];
  attempt: number;
  reconnectAttempts: number;
  muted: boolean;
  visualSource: LiveVisualSource | null;
  visualStream: MediaStream | null;
  visualError: string | null;
  cameraFacingMode: CameraFacingMode;
  assistantAudioStarted: boolean;
  pendingToolCall: LiveToolCall | null;
  activeToolNames: ReadonlyMap<string, string>;
  initialContext: string | null;
  pendingContext: string | null;
  conversationStartedAt: number | null;
  conversationIdentifier: string | null;
}

export function createInitialLiveConversationContext(
  input: LiveConversationInput
): LiveConversationContext {
  return {
    userId: input.userId,
    ports: input.ports,
    conversationActor: null,
    session: null,
    provider: null,
    sessionId: null,
    transport: null,
    error: null,
    transcripts: input.savedConversation?.messages.map(({ id, role, text }) => ({ id, role, text })) ?? [],
    excludedProviders: [],
    attempt: 0,
    reconnectAttempts: 0,
    muted: false,
    visualSource: null,
    visualStream: null,
    visualError: null,
    cameraFacingMode: 'environment',
    assistantAudioStarted: false,
    pendingToolCall: null,
    activeToolNames: new Map(),
    initialContext: input.initialContext ?? null,
    pendingContext: input.initialContext ?? null,
    conversationStartedAt: input.savedConversation?.createdAt ?? null,
    conversationIdentifier: input.savedConversation?.id ?? null
  };
}

export function liveConversationID(
  snapshot: SnapshotFrom<typeof liveConversationMachine>
): string | null {
  switch (snapshot.value) {
    case 'connecting':
    case 'listening':
    case 'thinking':
    case 'speaking':
    case 'reconnecting':
      return snapshot.context.conversationIdentifier ?? snapshot.context.sessionId;
    case 'idle':
    case 'requestingPermission':
    case 'creatingSession':
    case 'failed':
    case 'ended':
      return null;
    default:
      return null;
  }
}

export const liveConversationMachine = setup({
  types: {
    context: {} as LiveConversationContext,
    input: {} as LiveConversationInput,
    events: {} as LiveConversationEvent
  },
  actors: {
    liveConversation: createLiveConversationActor()
  },
  guards: {
    isProviderEligible: ({ context, event }) =>
      event.type === 'session.created' &&
      !context.excludedProviders.includes(event.session.provider),
    canFallbackBeforeAudio: ({ context }) =>
      !context.assistantAudioStarted &&
      context.provider !== null &&
      !context.excludedProviders.includes(context.provider),
    canReconnectAfterAudio: ({ context }) =>
      context.assistantAudioStarted &&
      context.reconnectAttempts < 1 &&
      context.provider !== null,
    canUseVisual: ({ context }) =>
      context.provider === 'vertex-gemini' &&
      context.session !== null,
    canSwitchCamera: ({ context }) =>
      context.visualSource === 'camera',
    canFallbackProviderError: ({ context, event }) => {
      if (
        context.assistantAudioStarted ||
        context.provider === null ||
        context.excludedProviders.includes(context.provider) ||
        event.type !== 'transport.error'
      ) {
        return false;
      }
      const code = event.error.code.toLowerCase();
      return (
        event.error.retryable ||
        code === 'rate_limited' ||
        code === 'rate_limit_exceeded' ||
        code.includes('throttl')
      );
    }
  },
  actions: {
    resetForStart: assign(({ context, event, spawn }) => {
      const requestedContext =
        event.type === 'conversation.start' ? event.context : undefined;
      const previousConversation = event.type === 'conversation.resume'
        ? conversationRecordFromContext(context, context.transcripts)
        : null;
      return {
        ...createInitialLiveConversationContext({
          userId: context.userId,
          ports: context.ports,
          initialContext:
            previousConversation ? conversationContextText(previousConversation) : requestedContext?.trim()
              ? requestedContext
              : context.initialContext ?? undefined
        }),
        ...(previousConversation || (context.sessionId === null && context.conversationIdentifier) ? {
          transcripts: context.transcripts,
          conversationIdentifier: previousConversation?.id ?? context.conversationIdentifier,
          conversationStartedAt: previousConversation?.createdAt ?? context.conversationStartedAt
        } : {}),
        conversationActor: spawn('liveConversation', {
          input: {
            userId: context.userId,
            ports: context.ports
          }
        })
      };
    }),
    persistTranscripts: ({ context }) => {
      if (context.transcripts.length === 0) return;
      const record = conversationRecordFromContext(
        context,
        context.transcripts
      );
      if (record) {
        void context.ports.saveConversation(record).catch(() => undefined);
      }
    },
    stopConversation: enqueueActions(({ context, enqueue }) => {
      if (context.conversationActor) {
        enqueue.stopChild(context.conversationActor);
      }
      enqueue.assign({
        transcripts: [
          ...context.transcripts,
          ...Array.from(context.activeToolNames.values(), (name, index): LiveTranscriptEntry => ({
            id: `tool-cancel-${context.transcripts.length + index}-${context.ports.now()}`,
            role: 'tool',
            text: `${name} — cancelled`
          }))
        ],
        activeToolNames: new Map(),
        pendingToolCall: null,
        conversationActor: null,
        pendingContext: null,
        initialContext: null,
        visualSource: null,
        visualStream: null,
        visualError: null
      });
    }),
    startScreenCapture: enqueueActions(({ context, enqueue }) => {
      if (context.conversationActor) {
        enqueue.sendTo(context.conversationActor, {
          type: 'startScreenCapture'
        });
      }
    }),
    startCameraCapture: enqueueActions(({ context, enqueue }) => {
      if (context.conversationActor) {
        enqueue.sendTo(context.conversationActor, {
          type: 'startCameraCapture'
        });
      }
    }),
    switchCamera: enqueueActions(({ context, enqueue }) => {
      if (context.conversationActor) {
        enqueue.sendTo(context.conversationActor, {
          type: 'switchCamera'
        });
      }
    }),
    stopVisualCapture: enqueueActions(({ context, enqueue }) => {
      if (context.conversationActor) {
        enqueue.sendTo(context.conversationActor, {
          type: 'stopVisualCapture'
        });
      }
    }),
    setVisualStarted: assign(({ event }) => ({
      visualSource:
        event.type === 'visual.started' ? event.source : null,
      visualStream:
        event.type === 'visual.started' ? event.stream : null,
      visualError: null,
      cameraFacingMode:
        event.type === 'visual.started'
          ? event.facingMode
          : 'environment'
    })),
    setVisualStopped: assign({
      visualSource: null,
      visualStream: null
    }),
    setVisualFailed: assign(({ event }) => ({
      visualSource: null,
      visualStream: null,
      visualError:
        event.type === 'visual.failed' ? event.message : null
    })),
    requestPermission: enqueueActions(({ context, enqueue }) => {
      if (context.conversationActor) {
        enqueue.sendTo(context.conversationActor, {
          type: 'requestPermission'
        });
      }
    }),
    createSession: enqueueActions(({ context, enqueue }) => {
      if (context.conversationActor) {
        enqueue.sendTo(context.conversationActor, {
          type: 'createSession',
          excludedProviders: context.excludedProviders,
          context: context.pendingContext ?? undefined
        });
      }
    }),
    connectTransport: enqueueActions(({ context, enqueue }) => {
      if (context.conversationActor && context.session) {
        enqueue.sendTo(context.conversationActor, {
          type: 'connectTransport',
          session: context.session
        });
      }
    }),
    startMicrophone: enqueueActions(({ context, enqueue }) => {
      if (context.conversationActor) {
        enqueue.sendTo(context.conversationActor, {
          type: 'startMicrophone'
        });
      }
    }),
    sendAudioToTransport: enqueueActions(({ context, event, enqueue }) => {
      if (
        event.type === 'microphone.audio' &&
        context.conversationActor
      ) {
        enqueue.sendTo(context.conversationActor, {
          type: 'sendAudio',
          audio: event.audio
        });
      }
    }),
    playAudio: enqueueActions(({ context, event, enqueue }) => {
      if (
        event.type === 'transport.audio' &&
        context.conversationActor
      ) {
        enqueue.sendTo(context.conversationActor, {
          type: 'playAudio',
          audio: event.audio
        });
      }
    }),
    interrupt: enqueueActions(({ context, enqueue }) => {
      if (context.conversationActor) {
        enqueue.sendTo(context.conversationActor, {
          type: 'interrupt'
        });
      }
    }),
    setMuted: enqueueActions(({ context, enqueue }) => {
      const muted = !context.muted;
      enqueue.assign({ muted });
      if (context.conversationActor) {
        enqueue.sendTo(context.conversationActor, {
          type: 'setMuted',
          muted
        });
      }
    }),
    syncMediaSession: enqueueActions(
      ({ context, enqueue }, params: { status: string }) => {
        if (!context.conversationActor) return;
        enqueue.sendTo(context.conversationActor, {
          type: 'syncMediaSession',
          status: params.status,
          muted: context.muted
        });
      }
    ),
    markAssistantAudio: assign({
      assistantAudioStarted: true
    }),
    appendTranscript: enqueueActions(({ context, event, enqueue }) => {
      if (event.type !== 'transport.transcript') return;
      if (event.text.length === 0) return;

      let transcripts = context.transcripts;
      const lastEntry = transcripts[transcripts.length - 1];
      if (lastEntry && lastEntry.role === event.role) {
        const needsSpace = event.append
          ? event.appendWithSpace === true
          : true;
        const hasBoundaryWhitespace =
          lastEntry.text.endsWith(' ') ||
          event.text.startsWith(' ');
        const separator =
          needsSpace && !hasBoundaryWhitespace ? ' ' : '';
        transcripts = [
          ...transcripts.slice(0, -1),
          {
            ...lastEntry,
            text: lastEntry.text + separator + event.text
          }
        ];
      } else {
        transcripts = [
          ...transcripts,
          {
            id: `${event.role}-${transcripts.length}-${context.ports.now()}`,
            role: event.role,
            text: event.text
          }
        ];
      }
      enqueue.assign({ transcripts });
      const record = conversationRecordFromContext(context, transcripts);
      if (record) {
        void context.ports.saveConversation(record).catch(() => undefined);
      }
    }),
    excludeCurrentProvider: assign({
      excludedProviders: ({ context }) => {
        const provider = context.provider;
        if (
          !provider ||
          context.excludedProviders.includes(provider)
        ) {
          return context.excludedProviders;
        }
        return [...context.excludedProviders, provider];
      }
    }),
    reconnectSameProvider: assign({
      excludedProviders: ({ context }) =>
        LIVE_PROVIDERS.filter(
          (provider) => provider !== context.provider
        ),
      reconnectAttempts: ({ context }) => context.reconnectAttempts + 1
    }),
    setTransportFailure: assign({
      error: ({ event }) => {
        if (event.type === 'transport.closed') {
          return {
            code: 'connection_closed',
            message: event.reason ?? 'The live connection closed.',
            retryable: false
          };
        }
        if (event.type === 'transport.failed') {
          return {
            code: 'connection_failed',
            message: event.message ?? 'The live connection failed.',
            retryable: false
          };
        }
        return {
          code: 'live_conversation_failed',
          message: 'The live conversation could not continue.',
          retryable: false
        };
      }
    }),
    parseTransportMessage: enqueueActions(
      ({ context, event, enqueue }) => {
        if (event.type !== 'transport.message') return;

        const payload = event.payload;
        const text = new TextDecoder().decode(payload);
        if (!text.trimStart().startsWith('{')) {
          enqueue.raise({ type: 'transport.audio', audio: payload });
          return;
        }

        try {
          const parsed: unknown = JSON.parse(text);
          if (
            typeof parsed !== 'object' ||
            parsed === null ||
            Array.isArray(parsed)
          ) {
            return;
          }
          const root = parsed as Record<string, unknown>;

          if (context.transport?.type === 'aws.websocket') {
            const eventValue = root.event;
            if (
              typeof eventValue !== 'object' ||
              eventValue === null ||
              Array.isArray(eventValue)
            ) {
              return;
            }
            const awsEvent = eventValue as Record<string, unknown>;

            const audioOutput = awsEvent.audioOutput;
            if (
              typeof audioOutput === 'object' &&
              audioOutput !== null &&
              !Array.isArray(audioOutput)
            ) {
              const content = (
                audioOutput as Record<string, unknown>
              ).content;
              if (typeof content === 'string') {
                const binary = globalThis.atob(content);
                const audio = new Uint8Array(binary.length);
                for (let index = 0; index < binary.length; index += 1) {
                  audio[index] = binary.charCodeAt(index);
                }
                enqueue.raise({ type: 'transport.audio', audio });
              }
              return;
            }

            const textOutput = awsEvent.textOutput;
            if (
              typeof textOutput === 'object' &&
              textOutput !== null &&
              !Array.isArray(textOutput)
            ) {
              const textRecord = textOutput as Record<string, unknown>;
              if (typeof textRecord.content === 'string') {
                enqueue.raise({
                  type: 'transport.transcript',
                  role:
                    textRecord.role === 'USER' ? 'user' : 'assistant',
                  text: textRecord.content,
                  append: true,
                  appendWithSpace: true
                });
              }
              return;
            }

            const toolUse = awsEvent.toolUse;
            if (
              typeof toolUse === 'object' &&
              toolUse !== null &&
              !Array.isArray(toolUse)
            ) {
              const toolUseRecord = toolUse as Record<string, unknown>;
              const name =
                typeof toolUseRecord.toolName === 'string'
                  ? toolUseRecord.toolName
                  : '';
              const callId =
                typeof toolUseRecord.toolUseId === 'string'
                  ? toolUseRecord.toolUseId
                  : '';
              let argumentsValue: unknown = {};
              if (typeof toolUseRecord.content === 'string') {
                try {
                  argumentsValue = JSON.parse(toolUseRecord.content);
                } catch {
                  argumentsValue = {};
                }
              }
              if (name && callId) {
                enqueue.raise({
                  type: 'transport.toolCall',
                  call: {
                    name,
                    callId,
                    contentId:
                      typeof toolUseRecord.contentId === 'string'
                        ? toolUseRecord.contentId
                        : undefined,
                    arguments:
                      typeof argumentsValue === 'object' &&
                      argumentsValue !== null &&
                      !Array.isArray(argumentsValue)
                        ? (argumentsValue as Record<string, unknown>)
                        : {}
                  }
                });
              }
              return;
            }

            if (awsEvent.completionEnd !== undefined) {
              enqueue.raise({ type: 'transport.turnComplete' });
              return;
            }

            if (awsEvent.sessionEnd !== undefined) {
              enqueue.raise({
                type: 'transport.sessionEnded',
                reason: 'The AWS live session ended.'
              });
              return;
            }

            const errorValue = awsEvent.error;
            if (
              typeof errorValue === 'object' &&
              errorValue !== null &&
              !Array.isArray(errorValue)
            ) {
              const errorRecord = errorValue as Record<string, unknown>;
              enqueue.raise({
                type: 'transport.error',
                error: {
                  code:
                    typeof errorRecord.code === 'string'
                      ? errorRecord.code
                      : 'unknown',
                  message:
                    typeof errorRecord.message === 'string'
                      ? errorRecord.message
                      : 'The live provider reported an error.',
                  retryable:
                    typeof errorRecord.retryable === 'boolean'
                      ? errorRecord.retryable
                      : false
                }
              });
            }
            return;
          }

          const type = root.type;
          if (typeof type !== 'string') return;

          if (type === 'tool_call' && typeof root.name === 'string') {
            const callId =
              typeof root.callId === 'string' ? root.callId : '';
            if (callId) {
              enqueue.raise({
                type: 'transport.toolCall',
                call: {
                  name: root.name,
                  callId,
                  arguments:
                      typeof root.arguments === 'object' &&
                      root.arguments !== null &&
                      !Array.isArray(root.arguments)
                        ? (root.arguments as Record<string, unknown>)
                        : {}
                }
              });
            }
            return;
          }

          if (
            type === 'response.function_call_arguments.done' &&
            typeof root.name === 'string' &&
            typeof root.call_id === 'string'
          ) {
            let argumentsValue: unknown = {};
            if (typeof root.arguments === 'string') {
              try {
                argumentsValue = JSON.parse(root.arguments);
              } catch {
                argumentsValue = {};
              }
            }
            enqueue.raise({
              type: 'transport.toolCall',
              call: {
                name: root.name,
                callId: root.call_id,
                arguments:
                      typeof argumentsValue === 'object' &&
                      argumentsValue !== null &&
                      !Array.isArray(argumentsValue)
                        ? (argumentsValue as Record<string, unknown>)
                        : {}
              }
            });
            return;
          }

          if (type === 'audio' && typeof root.audio === 'string') {
            const binary = globalThis.atob(root.audio);
            const audio = new Uint8Array(binary.length);
            for (let index = 0; index < binary.length; index += 1) {
              audio[index] = binary.charCodeAt(index);
            }
            enqueue.raise({ type: 'transport.audio', audio });
            return;
          }

          if (
            (type === 'response.audio.delta' ||
              type === 'response.output_audio.delta') &&
            typeof root.delta === 'string'
          ) {
            const binary = globalThis.atob(root.delta);
            const audio = new Uint8Array(binary.length);
            for (let index = 0; index < binary.length; index += 1) {
              audio[index] = binary.charCodeAt(index);
            }
            enqueue.raise({ type: 'transport.audio', audio });
            return;
          }

          if (type === 'transcript' && typeof root.text === 'string') {
            enqueue.raise({
              type: 'transport.transcript',
              role: root.role === 'user' ? 'user' : 'assistant',
              text: root.text
            });
            return;
          }

          if (
            (type === 'response.audio_transcript.delta' ||
              type === 'output_audio_transcript.delta') &&
            typeof root.delta === 'string'
          ) {
            enqueue.raise({
              type: 'transport.transcript',
              role: 'assistant',
              text: root.delta,
              append: true
            });
            return;
          }

          if (
            type ===
              'conversation.item.input_audio_transcription.completed' &&
            typeof root.transcript === 'string'
          ) {
            enqueue.raise({
              type: 'transport.transcript',
              role: 'user',
              text: root.transcript
            });
            return;
          }

          if (type === 'turn_complete' || type === 'response.done') {
            enqueue.raise({ type: 'transport.turnComplete' });
            return;
          }

          if (type === 'session_ended' || type === 'session.ended') {
            enqueue.raise({
              type: 'transport.sessionEnded',
              reason:
                typeof root.reason === 'string'
                  ? root.reason
                  : 'Session ended.'
            });
            return;
          }

          if (type === 'error') {
            const errorValue = root.error;
            if (
              typeof errorValue === 'object' &&
              errorValue !== null &&
              !Array.isArray(errorValue)
            ) {
              const errorRecord = errorValue as Record<string, unknown>;
              enqueue.raise({
                type: 'transport.error',
                error: {
                  code:
                    typeof errorRecord.code === 'string'
                      ? errorRecord.code
                      : 'unknown',
                  message:
                    typeof errorRecord.message === 'string'
                      ? errorRecord.message
                      : 'The live provider reported an error.',
                  retryable:
                    typeof errorRecord.retryable === 'boolean'
                      ? errorRecord.retryable
                      : false
                }
              });
            }
          }
        } catch {
          // * Malformed transport messages are ignored.
        }
      }
    )
  }
}).createMachine({
  id: 'liveConversation',
  context: ({ input }) => createInitialLiveConversationContext(input),
  initial: 'idle',
  on: {
    'visual.screenStartRequested': {
      guard: 'canUseVisual',
      actions: 'startScreenCapture'
    },
    'visual.cameraStartRequested': {
      guard: 'canUseVisual',
      actions: 'startCameraCapture'
    },
    'visual.switchCameraRequested': {
      guard: 'canSwitchCamera',
      actions: 'switchCamera'
    },
    'visual.stopRequested': {
      actions: 'stopVisualCapture'
    },
    'visual.started': {
      actions: 'setVisualStarted'
    },
    'visual.stopped': {
      actions: 'setVisualStopped'
    },
    'visual.failed': {
      actions: 'setVisualFailed'
    },
    'transport.toolCall': {
      guard: ({ context, event }) => !!context.conversationActor && !context.activeToolNames.has(event.call.callId),
      actions: [assign({
        pendingToolCall: ({ event }) =>
          event.type === 'transport.toolCall' ? event.call : null,
        activeToolNames: ({ context, event }) => new Map(context.activeToolNames).set(event.call.callId, event.call.name.replaceAll('_', ' ')),
        transcripts: ({ context, event }) => [...context.transcripts, {
          id: `tool-start-${context.transcripts.length}-${context.ports.now()}`,
          role: 'tool',
          text: `${event.call.name.replaceAll('_', ' ')} — started`
        }]
      }), 'persistTranscripts']
    },
    'folder.shared': {
      actions: ({ context, event }) => {
        context.conversationActor?.send({
          type: 'sendText',
          text: `I shared a folder for this conversation. Its file-tool shareId is ${event.shareIdentifier}.`
        });
      }
    },
    'tool.responseSubmitted': {
      actions: [assign({
        transcripts: ({ context, event }) => {
          const name = context.activeToolNames.get(event.response.callId);
          if (!context.conversationActor || !name) return context.transcripts;
          const status = event.response.response.status;
          const outcome = status === 'ok' || status === 'submitted' ? 'completed'
            : status === 'cancelled' ? 'cancelled'
            : status === 'error' || status === 'failed' ? 'failed' : 'returned a result';
          return [...context.transcripts, {
            id: `tool-result-${context.transcripts.length}-${context.ports.now()}`,
            role: 'tool',
            text: `${name} — ${outcome}`
          }];
        }
      }), assign({ activeToolNames: ({ context, event }) => {
        const remaining = new Map(context.activeToolNames);
        remaining.delete(event.response.callId);
        return remaining;
      } }), 'persistTranscripts', ({ context, event }) => {
        if (event.type !== 'tool.responseSubmitted') return;
        context.conversationActor?.send({
          type: 'sendToolResponse',
          response: event.response
        });
      }]
    },
    'tool.callHandled': {
      actions: assign({ pendingToolCall: () => null })
    }
  },
  states: {
    idle: {
      on: {
        'conversation.start': {
          target: 'requestingPermission',
          actions: 'resetForStart'
        }
      }
    },
    requestingPermission: {
      tags: ['busy'],
      entry: [
        { type: 'syncMediaSession', params: { status: 'Starting…' } },
        'requestPermission'
      ],
      on: {
        'permission.granted': 'creatingSession',
        'permission.denied': {
          target: 'failed',
          actions: assign({
            error: ({ event }) => ({
              code: 'permission_denied',
              message: event.message,
              retryable: false
            })
          })
        },
        'conversation.end': 'ended'
      }
    },
    creatingSession: {
      tags: ['busy'],
      entry: [
        { type: 'syncMediaSession', params: { status: 'Starting…' } },
        assign({ attempt: ({ context }) => context.attempt + 1 }),
        'createSession'
      ],
      on: {
        'session.created': [
          {
            guard: 'isProviderEligible',
            target: 'connecting',
            actions: assign({
              session: ({ event }) => event.session,
              provider: ({ event }) => event.session.provider,
              sessionId: ({ event }) => event.session.sessionId,
              transport: ({ event }) => event.session.transport,
              error: null,
              conversationStartedAt: ({ context }) =>
                context.conversationStartedAt ?? context.ports.now()
            })
          },
          {
            target: 'failed',
            actions: assign({
              error: ({ event }) => ({
                code: 'provider_reused',
                message: `The live service returned ${event.session.provider} after it was excluded.`,
                retryable: false
              })
            })
          }
        ],
        'session.failed': {
          target: 'failed',
          actions: assign({
            error: ({ event }) => event.error
          })
        },
        'conversation.end': 'ended'
      }
    },
    connecting: {
      tags: ['busy'],
      entry: [
        { type: 'syncMediaSession', params: { status: 'Connecting…' } },
        'connectTransport'
      ],
      on: {
        'transport.opened': {
          target: 'listening',
          actions: 'startMicrophone'
        },
        'transport.audioStarted': {
          target: 'listening',
          actions: ['markAssistantAudio', 'startMicrophone']
        },
        'transport.failed': [
          {
            guard: 'canFallbackBeforeAudio',
            target: 'reconnecting',
            actions: 'excludeCurrentProvider'
          },
          {
            target: 'failed',
            actions: 'setTransportFailure'
          }
        ],
        'transport.closed': [
          {
            guard: 'canFallbackBeforeAudio',
            target: 'reconnecting',
            actions: 'excludeCurrentProvider'
          },
          {
            target: 'failed',
            actions: 'setTransportFailure'
          }
        ],
        'conversation.muteToggled': {
          actions: 'setMuted'
        },
        'conversation.interrupt': {
          actions: 'interrupt'
        },
        'conversation.end': 'ended'
      }
    },
    listening: {
      entry: [
        { type: 'syncMediaSession', params: { status: 'Listening' } }
      ],
      on: {
        'transport.message': {
          actions: 'parseTransportMessage'
        },
        'transport.audio': {
          target: 'speaking',
          actions: ['markAssistantAudio', 'playAudio']
        },
        'transport.audioStarted': {
          target: 'speaking',
          actions: 'markAssistantAudio'
        },
        'transport.transcript': [
          {
            guard: ({ event }) =>
              event.type === 'transport.transcript' &&
              event.role === 'user',
            target: 'thinking',
            actions: ['appendTranscript', 'persistTranscripts']
          },
          {
            target: 'speaking',
            actions: ['appendTranscript', 'persistTranscripts']
          }
        ],
        'transport.turnComplete': 'listening',
        'transport.sessionEnded': 'ended',
        'transport.error': [
          {
            guard: 'canFallbackProviderError',
            target: 'reconnecting',
            actions: 'excludeCurrentProvider'
          },
          {
            target: 'failed',
            actions: assign({
              error: ({ event }) =>
                event.type === 'transport.error'
                  ? event.error
                  : {
                      code: 'live_conversation_failed',
                      message: 'The live conversation failed.',
                      retryable: false
                    }
            })
          }
        ],
        'transport.failed': [
          {
            guard: 'canFallbackBeforeAudio',
            target: 'reconnecting',
            actions: 'excludeCurrentProvider'
          },
          {
            guard: 'canReconnectAfterAudio',
            target: 'reconnecting',
            actions: 'reconnectSameProvider'
          },
          {
            target: 'failed',
            actions: 'setTransportFailure'
          }
        ],
        'transport.closed': [
          {
            guard: 'canFallbackBeforeAudio',
            target: 'reconnecting',
            actions: 'excludeCurrentProvider'
          },
          {
            guard: 'canReconnectAfterAudio',
            target: 'reconnecting',
            actions: 'reconnectSameProvider'
          },
          {
            target: 'failed',
            actions: 'setTransportFailure'
          }
        ],
        'microphone.audio': {
          actions: 'sendAudioToTransport'
        },
        'microphone.failed': {
          target: 'failed',
          actions: assign({
            error: ({ event }) => ({
              code: 'microphone_failed',
              message: event.message,
              retryable: false
            })
          })
        },
        'playback.failed': {
          target: 'failed',
          actions: assign({
            error: ({ event }) => ({
              code: 'playback_failed',
              message: event.message,
              retryable: false
            })
          })
        },
        'playback.drained': 'listening',
        'conversation.muteToggled': {
          actions: 'setMuted'
        },
        'conversation.interrupt': {
          actions: 'interrupt'
        },
        'conversation.end': 'ended'
      }
    },
    thinking: {
      entry: [
        { type: 'syncMediaSession', params: { status: 'Thinking…' } }
      ],
      on: {
        'transport.message': {
          actions: 'parseTransportMessage'
        },
        'transport.audio': {
          target: 'speaking',
          actions: ['markAssistantAudio', 'playAudio']
        },
        'transport.audioStarted': {
          target: 'speaking',
          actions: 'markAssistantAudio'
        },
        'transport.transcript': [
          {
            guard: ({ event }) =>
              event.type === 'transport.transcript' &&
              event.role === 'user',
            target: 'thinking',
            actions: ['appendTranscript', 'persistTranscripts']
          },
          {
            target: 'speaking',
            actions: ['appendTranscript', 'persistTranscripts']
          }
        ],
        'transport.turnComplete': 'listening',
        'transport.sessionEnded': 'ended',
        'transport.error': [
          {
            guard: 'canFallbackProviderError',
            target: 'reconnecting',
            actions: 'excludeCurrentProvider'
          },
          {
            target: 'failed',
            actions: assign({
              error: ({ event }) =>
                event.type === 'transport.error'
                  ? event.error
                  : {
                      code: 'live_conversation_failed',
                      message: 'The live conversation failed.',
                      retryable: false
                    }
            })
          }
        ],
        'transport.failed': [
          {
            guard: 'canFallbackBeforeAudio',
            target: 'reconnecting',
            actions: 'excludeCurrentProvider'
          },
          {
            guard: 'canReconnectAfterAudio',
            target: 'reconnecting',
            actions: 'reconnectSameProvider'
          },
          {
            target: 'failed',
            actions: 'setTransportFailure'
          }
        ],
        'transport.closed': [
          {
            guard: 'canFallbackBeforeAudio',
            target: 'reconnecting',
            actions: 'excludeCurrentProvider'
          },
          {
            guard: 'canReconnectAfterAudio',
            target: 'reconnecting',
            actions: 'reconnectSameProvider'
          },
          {
            target: 'failed',
            actions: 'setTransportFailure'
          }
        ],
        'microphone.audio': {
          actions: 'sendAudioToTransport'
        },
        'microphone.failed': {
          target: 'failed',
          actions: assign({
            error: ({ event }) => ({
              code: 'microphone_failed',
              message: event.message,
              retryable: false
            })
          })
        },
        'playback.failed': {
          target: 'failed',
          actions: assign({
            error: ({ event }) => ({
              code: 'playback_failed',
              message: event.message,
              retryable: false
            })
          })
        },
        'conversation.muteToggled': {
          actions: 'setMuted'
        },
        'conversation.interrupt': {
          actions: 'interrupt'
        },
        'conversation.end': 'ended'
      }
    },
    speaking: {
      entry: [
        { type: 'syncMediaSession', params: { status: 'Speaking' } }
      ],
      on: {
        'transport.message': {
          actions: 'parseTransportMessage'
        },
        'transport.audio': {
          target: 'speaking',
          actions: ['markAssistantAudio', 'playAudio']
        },
        'transport.audioStarted': {
          target: 'speaking',
          actions: 'markAssistantAudio'
        },
        'transport.transcript': [
          {
            guard: ({ event }) =>
              event.type === 'transport.transcript' &&
              event.role === 'user',
            target: 'thinking',
            actions: ['appendTranscript', 'persistTranscripts']
          },
          {
            target: 'speaking',
            actions: ['appendTranscript', 'persistTranscripts']
          }
        ],
        'transport.turnComplete': 'listening',
        'playback.drained': 'listening',
        'transport.sessionEnded': 'ended',
        'transport.error': {
          target: 'failed',
          actions: assign({
            error: ({ event }) =>
              event.type === 'transport.error'
                ? event.error
                : {
                    code: 'live_conversation_failed',
                    message: 'The live conversation failed.',
                    retryable: false
                  }
          })
        },
        'transport.failed': [
          {
            guard: 'canReconnectAfterAudio',
            target: 'reconnecting',
            actions: 'reconnectSameProvider'
          },
          {
            target: 'failed',
            actions: 'setTransportFailure'
          }
        ],
        'transport.closed': [
          {
            guard: 'canReconnectAfterAudio',
            target: 'reconnecting',
            actions: 'reconnectSameProvider'
          },
          {
            target: 'failed',
            actions: 'setTransportFailure'
          }
        ],
        'microphone.audio': {
          actions: 'sendAudioToTransport'
        },
        'microphone.failed': {
          target: 'failed',
          actions: assign({
            error: ({ event }) => ({
              code: 'microphone_failed',
              message: event.message,
              retryable: false
            })
          })
        },
        'playback.failed': {
          target: 'failed',
          actions: assign({
            error: ({ event }) => ({
              code: 'playback_failed',
              message: event.message,
              retryable: false
            })
          })
        },
        'conversation.muteToggled': {
          actions: 'setMuted'
        },
        'conversation.interrupt': {
          target: 'listening',
          actions: 'interrupt'
        },
        'conversation.end': 'ended'
      }
    },
    reconnecting: {
      tags: ['busy'],
      entry: [
        { type: 'syncMediaSession', params: { status: 'Reconnecting…' } },
        assign({ attempt: ({ context }) => context.attempt + 1 }),
        'createSession'
      ],
      on: {
        'session.created': [
          {
            guard: 'isProviderEligible',
            target: 'connecting',
            actions: assign({
              session: ({ event }) => event.session,
              provider: ({ event }) => event.session.provider,
              sessionId: ({ event }) => event.session.sessionId,
              transport: ({ event }) => event.session.transport,
              error: null
            })
          },
          {
            target: 'failed',
            actions: assign({
              error: ({ event }) => ({
                code: 'provider_reused',
                message: `The live service returned ${event.session.provider} after it was excluded.`,
                retryable: false
              })
            })
          }
        ],
        'session.failed': {
          target: 'failed',
          actions: assign({
            error: ({ event }) => event.error
          })
        },
        'transport.opened': {
          target: 'listening',
          actions: 'startMicrophone'
        },
        'transport.audioStarted': {
          target: 'listening',
          actions: ['markAssistantAudio', 'startMicrophone']
        },
        'conversation.end': 'ended'
      }
    },
    failed: {
      entry: ['stopConversation', 'persistTranscripts'],
      on: {
        'conversation.start': {
          target: 'requestingPermission',
          actions: 'resetForStart'
        }
      }
    },
    ended: {
      entry: ['stopConversation', 'persistTranscripts'],
      on: {
        'conversation.resume': {
          target: 'requestingPermission',
          actions: 'resetForStart'
        },
        'conversation.start': {
          target: 'requestingPermission',
          actions: 'resetForStart'
        }
      }
    }
  }
});

export interface LiveConversationActorInput {
  userId: string;
  ports: LiveConversationPorts;
}

export function createLiveConversationActor() {
  return fromCallback<
    LiveConversationActorCommand,
    LiveConversationActorInput,
    LiveConversationEvent
  >(({ input, sendBack, receive }) => {
    const { ports, userId } = input;
    let mediaStream: MediaStream | null = null;
    let audioContext: AudioContext | null = null;
    let capture: Pcm16AudioCapture | null = null;
    let player: Pcm16AudioPlayer | null = null;
    let connection: LiveTransportConnection | null = null;
    let preparation: PreparedWebRtcSession | null = null;
    let sessionAbortController: AbortController | null = null;
    let transportGeneration = 0;
    let microphoneGeneration = 0;
    let visualGeneration = 0;
    let visualFrameTimer: ReturnType<typeof setInterval> | null = null;
    let visualStream: MediaStream | null = null;
    let visualVideo: HTMLVideoElement | null = null;
    let visualSource: LiveVisualSource | null = null;
    let visualEncoding = false;
    let cameraFacingMode: CameraFacingMode = 'environment';
    let stopped = false;
    const mediaSession =
      typeof navigator !== 'undefined' ? navigator.mediaSession : undefined;
    let mediaSessionStatus = '';
    let mediaSessionMuted = false;
    let mediaSessionActive = false;

    const send = (event: LiveConversationEvent) => {
      if (!stopped) {
        sendBack(event);
      }
    };

    const updateMediaSession = () => {
      if (!mediaSession) return;
      try {
        if (!mediaSessionActive) {
          mediaSession.metadata = null;
          mediaSession.playbackState = 'none';
          if (typeof mediaSession.setMicrophoneActive === 'function') {
            void mediaSession.setMicrophoneActive(false).catch(() => undefined);
          }
          return;
        }
        if (typeof MediaMetadata !== 'undefined') {
          mediaSession.metadata = new MediaMetadata({
            title: 'Agent P is in a live conversation',
            artist: mediaSessionMuted
              ? `${mediaSessionStatus} · Muted`
              : mediaSessionStatus,
            album: 'Agent Please',
            artwork: [
              {
                src: '/icons/icon-512.png',
                sizes: '512x512',
                type: 'image/png'
              }
            ]
          });
        }
        mediaSession.playbackState = 'playing';
        if (typeof mediaSession.setMicrophoneActive === 'function') {
          void mediaSession
            .setMicrophoneActive(!mediaSessionMuted)
            .catch(() => undefined);
        }
      } catch {
        // * Media Session is optional and may be disabled by the browser.
      }
    };

    const setMediaSessionActionHandler = (
      action: 'togglemicrophone' | 'hangup' | 'stop',
      handler: (() => void) | null
    ) => {
      if (!mediaSession) return;
      try {
        mediaSession.setActionHandler(
          action as MediaSessionAction,
          handler
        );
      } catch {
        // * Video-conferencing actions are not supported everywhere.
      }
    };

    setMediaSessionActionHandler('togglemicrophone', () => {
      send({ type: 'conversation.muteToggled' });
    });
    setMediaSessionActionHandler('hangup', () => {
      send({ type: 'conversation.end' });
    });
    setMediaSessionActionHandler('stop', () => {
      send({ type: 'conversation.end' });
    });

    const stopCapture = () => {
      microphoneGeneration += 1;
      capture?.stop();
      capture = null;
    };

    const stopVisualCapture = () => {
      visualGeneration += 1;
      if (visualFrameTimer !== null) {
        clearInterval(visualFrameTimer);
        visualFrameTimer = null;
      }
      visualEncoding = false;
      if (visualStream) {
        for (const track of visualStream.getTracks()) {
          track.stop();
        }
        visualStream = null;
      }
      if (visualVideo) {
        visualVideo.srcObject = null;
        visualVideo = null;
      }
      visualSource = null;
    };

    const stopTransport = () => {
      transportGeneration += 1;
      const hadVisualSource = visualSource !== null;
      stopVisualCapture();
      if (hadVisualSource) {
        send({ type: 'visual.stopped' });
      }
      const activeConnection = connection;
      connection = null;
      activeConnection?.close();

      const activePreparation = preparation;
      preparation = null;
      activePreparation?.close();
    };

    const startVisualCapture = async (source: LiveVisualSource) => {
      stopVisualCapture();
      const generation = visualGeneration;
      if (!connection?.sendVideo) {
        send({
          type: 'visual.failed',
          message: 'Visual sharing needs a Gemini Live session.'
        });
        return;
      }
      try {
        let stream: MediaStream;
        if (source === 'screen') {
          if (!ports.getDisplayMedia) {
            throw new Error(
              'Screen sharing is not available in this browser.'
            );
          }
          stream = await ports.getDisplayMedia({
            video: true,
            audio: false
          });
        } else {
          stream = await ports.getUserMedia({
            video: { facingMode: { ideal: cameraFacingMode } },
            audio: false
          });
        }
        if (stopped || generation !== visualGeneration) {
          for (const track of stream.getTracks()) {
            track.stop();
          }
          return;
        }
        const video = ports.createVideoElement
          ? ports.createVideoElement()
          : document.createElement('video');
        video.muted = true;
        video.playsInline = true;
        video.srcObject = stream;
        visualStream = stream;
        visualVideo = video;
        visualSource = source;
        await video.play();
        const canvas = ports.createCanvasElement
          ? ports.createCanvasElement()
          : document.createElement('canvas');
        const context = canvas.getContext('2d');
        if (!context) {
          throw new Error('Visual frame encoding is not available.');
        }
        const sendFrame = () => {
          if (
            visualEncoding ||
            stopped ||
            generation !== visualGeneration ||
            video.videoWidth === 0 ||
            video.videoHeight === 0
          ) {
            return;
          }
          canvas.width = video.videoWidth;
          canvas.height = video.videoHeight;
          context.drawImage(
            video,
            0,
            0,
            canvas.width,
            canvas.height
          );
          visualEncoding = true;
          canvas.toBlob(
            (blob) => {
              void (async () => {
                try {
                  if (
                    !blob ||
                    stopped ||
                    generation !== visualGeneration
                  ) {
                    return;
                  }
                  const buffer = await blob.arrayBuffer();
                  if (
                    stopped ||
                    generation !== visualGeneration
                  ) {
                    return;
                  }
                  connection?.sendVideo?.(
                    new Uint8Array(buffer),
                    'image/jpeg'
                  );
                } finally {
                  visualEncoding = false;
                }
              })();
            },
            'image/jpeg',
            0.8
          );
        };
        visualFrameTimer = setInterval(sendFrame, 1_000);
        const track = stream.getVideoTracks()[0];
        track?.addEventListener('ended', () => {
          if (generation !== visualGeneration) return;
          stopVisualCapture();
          send({ type: 'visual.stopped' });
        });
        send({
          type: 'visual.started',
          source,
          stream,
          facingMode: cameraFacingMode
        });
      } catch (error) {
        if (generation !== visualGeneration) return;
        stopVisualCapture();
        send({
          type: 'visual.failed',
          message:
            error instanceof Error
              ? error.message
              : 'Visual sharing could not be started.'
        });
      }
    };

    const cleanup = () => {
      if (stopped) return;
      stopped = true;
      mediaSessionActive = false;
      updateMediaSession();
      setMediaSessionActionHandler('togglemicrophone', null);
      setMediaSessionActionHandler('hangup', null);
      setMediaSessionActionHandler('stop', null);
      sessionAbortController?.abort();
      sessionAbortController = null;
      stopCapture();
      player?.stop();
      player = null;
      stopVisualCapture();
      stopTransport();

      if (mediaStream) {
        for (const track of mediaStream.getTracks()) {
          track.stop();
        }
        mediaStream = null;
      }
    };

    receive((command) => {
      if (command.type === 'requestPermission') {
        void (async () => {
          try {
            const stream = await ports.getUserMedia({
              audio: LIVE_AUDIO_CONSTRAINTS
            });
            if (stopped) {
              for (const track of stream.getTracks()) {
                track.stop();
              }
              return;
            }
            mediaStream = stream;
            audioContext = ports.createAudioContext();
            if (audioContext.state !== 'running') {
              await audioContext.resume();
            }
            if (stopped) {
              for (const track of stream.getTracks()) {
                track.stop();
              }
              mediaStream = null;
              return;
            }
            send({ type: 'permission.granted' });
          } catch (error) {
            send({
              type: 'permission.denied',
              message:
                error instanceof Error
                  ? error.message
                  : 'Microphone access could not be started.'
            });
          }
        })();
        return;
      }

      if (command.type === 'createSession') {
        sessionAbortController?.abort();
        const abortController = new AbortController();
        sessionAbortController = abortController;
        stopTransport();
        stopCapture();
        player?.stop();
        player = null;

        const stream = mediaStream;
        if (!stream) {
          send({
            type: 'session.failed',
            error: {
              code: 'microphone_unavailable',
              message: 'Microphone access is not available.',
              retryable: false
            },
            provider: null
          });
          return;
        }

        void (async () => {
          let prepared: PreparedWebRtcSession | null = null;
          try {
            prepared = await ports.prepareWebRtcSession(stream);
          } catch {
            prepared = null;
          }

          if (stopped || abortController.signal.aborted) {
            prepared?.close();
            return;
          }
          preparation = prepared;

          const request: LiveSessionRequest = {
            ...(prepared ? { sdpOffer: prepared.offer } : {}),
            ...(command.excludedProviders.length > 0
              ? { excludedProviders: command.excludedProviders }
              : {}),
            ...(command.context ? { context: command.context } : {})
          };
          const result = await ports.createLiveSession({
            userId,
            request,
            signal: abortController.signal
          });

          if (stopped || abortController.signal.aborted) return;
          if (result.kind === 'created') {
            send({ type: 'session.created', session: result.session });
          } else {
            send({
              type: 'session.failed',
              error: result.error,
              provider: result.provider
            });
          }
        })();
        return;
      }

      if (command.type === 'connectTransport') {
        const previousConnection = connection;
        connection = null;
        previousConnection?.close();
        const generation = ++transportGeneration;
        const session = command.session;
        const sessionPreparation =
          session.transport.type === 'webrtc' ? preparation : null;
        if (session.transport.type !== 'webrtc') {
          preparation?.close();
          preparation = null;
        }

        void (async () => {
          try {
            const nextConnection = await ports.openTransport({
              session,
              mediaStream: mediaStream as MediaStream,
              audioContext: audioContext as AudioContext,
              webRtcPreparation: sessionPreparation,
              onEvent(event) {
                if (stopped || generation !== transportGeneration) return;
                if (event.type === 'opened') {
                  send({ type: 'transport.opened' });
                } else if (event.type === 'message') {
                  send({ type: 'transport.message', payload: event.payload });
                } else if (event.type === 'audio-started') {
                  send({ type: 'transport.audioStarted' });
                } else if (event.type === 'tool-call') {
                  send({ type: 'transport.toolCall', call: event.call });
                } else if (event.type === 'closed') {
                  send({ type: 'transport.closed', reason: event.reason });
                } else {
                  send({
                    type: 'transport.failed',
                    message: event.message,
                    statusCode: event.statusCode
                  });
                }
              }
            });

            if (stopped || generation !== transportGeneration) {
              nextConnection.close();
              return;
            }
            connection = nextConnection;
            if (session.transport.type === 'webrtc') {
              preparation = null;
            }
            await nextConnection.connect();
          } catch (error) {
            if (stopped || generation !== transportGeneration) return;
            send({
              type: 'transport.failed',
              message:
                error instanceof Error
                  ? error.message
                  : 'The transport could not be opened.',
              statusCode: null
            });
          }
        })();
        return;
      }

      if (command.type === 'startMicrophone') {
        if (
          connection?.usesPcmAudio === false ||
          !mediaStream ||
          !audioContext ||
          capture
        ) {
          return;
        }
        const generation = ++microphoneGeneration;
        const stream = mediaStream;
        const muted = stream
          .getAudioTracks()
          .every((track) => !track.enabled);
        void startPcm16AudioCapture({
          context: audioContext,
          stream,
          muted,
          outputSampleRate:
            connection?.provider === 'amazon-nova-sonic'
              ? AWS_INPUT_AUDIO_SAMPLE_RATE
              : LIVE_AUDIO_SAMPLE_RATE,
          onAudio(pcm16) {
            if (stopped || generation !== microphoneGeneration) return;
            send({ type: 'microphone.audio', audio: pcm16 });
          }
        })
          .then((nextCapture) => {
            if (stopped || generation !== microphoneGeneration) {
              nextCapture.stop();
              return;
            }
            capture = nextCapture;
          })
          .catch((error: unknown) => {
            if (stopped || generation !== microphoneGeneration) return;
            send({
              type: 'microphone.failed',
              message:
                error instanceof Error
                  ? error.message
                  : 'Microphone capture failed.'
            });
          });
        return;
      }

      if (command.type === 'sendToolResponse') {
        connection?.sendToolResponse(command.response);
        return;
      }

      if (command.type === 'sendText') {
        connection?.sendText(command.text);
        return;
      }

      if (command.type === 'sendAudio') {
        connection?.sendAudio(command.audio);
        return;
      }

      if (command.type === 'playAudio') {
        if (connection?.usesPcmAudio === false) return;
        try {
          if (!player && audioContext) {
            player = createPcm16AudioPlayer({
              context: audioContext,
              onDrained() {
                send({ type: 'playback.drained' });
              }
            });
          }
          player?.enqueuePcm16(command.audio);
        } catch (error) {
          send({
            type: 'playback.failed',
            message:
              error instanceof Error
                ? error.message
                : 'Audio playback failed.'
          });
        }
        return;
      }

      if (command.type === 'interrupt') {
        player?.flush();
        void connection?.interrupt();
        return;
      }

      if (command.type === 'startScreenCapture') {
        void startVisualCapture('screen');
        return;
      }

      if (command.type === 'startCameraCapture') {
        void startVisualCapture('camera');
        return;
      }

      if (command.type === 'switchCamera') {
        if (visualSource === 'camera') {
          cameraFacingMode =
            cameraFacingMode === 'user' ? 'environment' : 'user';
          void startVisualCapture('camera');
        }
        return;
      }

      if (command.type === 'stopVisualCapture') {
        stopVisualCapture();
        send({ type: 'visual.stopped' });
        return;
      }

      if (command.type === 'syncMediaSession') {
        mediaSessionStatus = command.status;
        mediaSessionMuted = command.muted;
        mediaSessionActive = true;
        updateMediaSession();
        return;
      }

      if (command.type === 'setMuted') {
        mediaSessionMuted = command.muted;
        updateMediaSession();
        capture?.setMuted(command.muted);
        if (mediaStream) {
          for (const track of mediaStream.getAudioTracks()) {
            track.enabled = !command.muted;
          }
        }
      }
    });

    return cleanup;
  });
}

export const LIVE_AUDIO_SAMPLE_RATE = 24_000;
const AWS_INPUT_AUDIO_SAMPLE_RATE = 16_000;

export const LIVE_AUDIO_CONSTRAINTS: MediaTrackConstraints = {
  echoCancellation: true,
  noiseSuppression: true,
  autoGainControl: true
};

export function floatToPcm16(samples: Float32Array): Int16Array {
  const pcm = new Int16Array(samples.length);
  for (let index = 0; index < samples.length; index += 1) {
    const sample = Math.max(-1, Math.min(1, samples[index] ?? 0));
    pcm[index] = sample < 0 ? Math.round(sample * 0x8000) : Math.round(sample * 0x7fff);
  }
  return pcm;
}

export function pcm16ToFloat32(samples: Int16Array): Float32Array {
  const floats = new Float32Array(samples.length);
  for (let index = 0; index < samples.length; index += 1) {
    const sample = samples[index] ?? 0;
    floats[index] = sample < 0 ? sample / 0x8000 : sample / 0x7fff;
  }
  return floats;
}

export function downsampleLinear(
  samples: Float32Array,
  inputSampleRate: number,
  outputSampleRate: number
): Float32Array {
  if (inputSampleRate <= 0 || outputSampleRate <= 0) {
    throw new Error('Sample rates must be positive.');
  }
  if (inputSampleRate === outputSampleRate) {
    return samples.slice();
  }

  const outputLength = Math.max(
    1,
    Math.floor((samples.length * outputSampleRate) / inputSampleRate)
  );
  const output = new Float32Array(outputLength);
  const ratio = inputSampleRate / outputSampleRate;

  for (let index = 0; index < outputLength; index += 1) {
    const position = index * ratio;
    const leftIndex = Math.floor(position);
    const rightIndex = Math.min(leftIndex + 1, samples.length - 1);
    const fraction = position - leftIndex;
    const left = samples[leftIndex] ?? 0;
    const right = samples[rightIndex] ?? left;
    output[index] = left + (right - left) * fraction;
  }

  return output;
}

export function encodePcm16Bytes(
  samples: Float32Array,
  inputSampleRate: number,
  outputSampleRate: number = LIVE_AUDIO_SAMPLE_RATE
): Uint8Array {
  const downsampled =
    inputSampleRate === outputSampleRate
      ? samples
      : downsampleLinear(samples, inputSampleRate, outputSampleRate);
  const pcm = floatToPcm16(downsampled);
  return new Uint8Array(pcm.buffer, pcm.byteOffset, pcm.byteLength);
}

const captureWorkletSource = `
class LivePcmCaptureProcessor extends AudioWorkletProcessor {
  constructor() {
    super();
    this.buffer = new Float32Array(2048);
    this.offset = 0;
  }

  process(inputs) {
    const channel = inputs[0] && inputs[0][0];
    if (!channel) return true;

    let index = 0;
    while (index < channel.length) {
      const count = Math.min(channel.length - index, this.buffer.length - this.offset);
      this.buffer.set(channel.subarray(index, index + count), this.offset);
      this.offset += count;
      index += count;
      if (this.offset === this.buffer.length) {
        this.port.postMessage(this.buffer.slice(0));
        this.offset = 0;
      }
    }
    return true;
  }
}

registerProcessor('live-pcm-capture', LivePcmCaptureProcessor);
`;

const workletModules = new WeakMap<AudioContext, Promise<void>>();
let sharedAudioContext: AudioContext | null = null;

export function getSharedAudioContext(): AudioContext {
  if (!sharedAudioContext || sharedAudioContext.state === 'closed') {
    sharedAudioContext = new AudioContext();
  }
  return sharedAudioContext;
}

export function unlockSharedAudioContext(): void {
  try {
    const context = getSharedAudioContext();
    if (context.state === 'suspended') {
      void context.resume();
    }
  } catch {
    // * The conversation actor reports microphone/audio failures through the machine.
  }
}

export interface Pcm16AudioCapture {
  setMuted(muted: boolean): void;
  stop(): void;
}

export interface Pcm16AudioCaptureOptions {
  context: AudioContext;
  stream: MediaStream;
  muted: boolean;
  outputSampleRate?: number;
  onAudio(pcm16: Uint8Array): void;
}

export async function startPcm16AudioCapture(
  options: Pcm16AudioCaptureOptions
): Promise<Pcm16AudioCapture> {
  const { context, stream } = options;
  if (!context.audioWorklet) {
    throw new Error('AudioWorklet is not available in this browser.');
  }

  let loading = workletModules.get(context);
  if (!loading) {
    const moduleUrl = URL.createObjectURL(
      new Blob([captureWorkletSource], { type: 'text/javascript' })
    );
    loading = context.audioWorklet.addModule(moduleUrl).finally(() => {
      URL.revokeObjectURL(moduleUrl);
    });
    workletModules.set(context, loading);
  }
  await loading;

  const source = context.createMediaStreamSource(stream);
  const node = new AudioWorkletNode(context, 'live-pcm-capture', {
    numberOfInputs: 1,
    numberOfOutputs: 1,
    outputChannelCount: [1],
    channelCount: 1,
    channelCountMode: 'explicit'
  });

  let muted = options.muted;
  node.port.onmessage = (event: MessageEvent<Float32Array>) => {
    if (muted || !(event.data instanceof Float32Array)) return;
    options.onAudio(
      encodePcm16Bytes(
        event.data,
        context.sampleRate,
        options.outputSampleRate ?? LIVE_AUDIO_SAMPLE_RATE
      )
    );
  };

  source.connect(node);
  node.connect(context.destination);

  return {
    setMuted(nextMuted: boolean) {
      muted = nextMuted;
    },
    stop() {
      node.port.onmessage = null;
      source.disconnect();
      node.disconnect();
    }
  };
}

export interface Pcm16AudioPlayer {
  enqueuePcm16(pcm16: Uint8Array): void;
  flush(): void;
  stop(): void;
}

export interface Pcm16AudioPlayerOptions {
  context: AudioContext;
  onDrained?: () => void;
}

export function createPcm16AudioPlayer(
  options: Pcm16AudioPlayerOptions
): Pcm16AudioPlayer {
  const { context } = options;
  const activeSources = new Set<AudioBufferSourceNode>();
  let nextStartTime = context.currentTime;
  let suppressDrain = false;

  return {
    enqueuePcm16(pcm16: Uint8Array) {
      const sampleCount = Math.floor(pcm16.byteLength / 2);
      if (sampleCount === 0) return;
      const pcm = new Int16Array(sampleCount);
      for (let index = 0; index < sampleCount; index += 1) {
        pcm[index] =
          (pcm16[index * 2] ?? 0) | ((pcm16[index * 2 + 1] ?? 0) << 8);
      }
      const samples = pcm16ToFloat32(pcm);
      if (samples.length === 0) return;

      if (context.state === 'suspended') {
        void context.resume();
      }

      const buffer = context.createBuffer(
        1,
        samples.length,
        LIVE_AUDIO_SAMPLE_RATE
      );
      buffer.copyToChannel(new Float32Array(samples), 0);

      const source = context.createBufferSource();
      source.buffer = buffer;
      source.connect(context.destination);
      activeSources.add(source);
      suppressDrain = false;

      source.onended = () => {
        activeSources.delete(source);
        source.disconnect();
        if (activeSources.size === 0 && !suppressDrain) {
          options.onDrained?.();
        }
      };

      const startTime = Math.max(context.currentTime, nextStartTime);
      source.start(startTime);
      nextStartTime = startTime + buffer.duration;
    },

    flush() {
      suppressDrain = true;
      for (const source of activeSources) {
        source.onended = null;
        try {
          source.stop();
        } catch {
          // * A source that already ended cannot be stopped again.
        }
        source.disconnect();
      }
      activeSources.clear();
      nextStartTime = context.currentTime;
    },

    stop() {
      this.flush();
    }
  };
}

export interface LiveTransportConnection {
  readonly provider: LiveProvider;
  readonly usesPcmAudio: boolean;
  connect(): Promise<void>;
  sendAudio(pcm16: Uint8Array): void;
  sendVideo?(video: Uint8Array, mimeType: string): void;
  sendText(text: string): void;
  sendToolResponse(response: LiveToolResponse): void;
  interrupt(): Promise<void>;
  end(): Promise<void>;
  close(): void;
}

export interface LiveTransportOpenInput {
  session: LiveSessionResponse;
  mediaStream: MediaStream;
  audioContext: AudioContext;
  webRtcPreparation: PreparedWebRtcSession | null;
  onEvent(event: LiveTransportEvent): void;
}

export interface LiveTransportAdapter {
  open(input: LiveTransportOpenInput): Promise<LiveTransportConnection>;
}

export interface PreparedWebRtcSession {
  readonly offer: string;
  open(input: {
    sdpAnswer: string;
    provider: LiveProvider;
    onEvent(event: LiveTransportEvent): void;
  }): Promise<LiveTransportConnection>;
  close(): void;
}

export interface RelayWebSocketTransportOptions {
  webSocketFactory?: (url: string) => WebSocket;
}

export function createRelayWebSocketTransport(
  options: RelayWebSocketTransportOptions = {}
): LiveTransportAdapter {
  return {
    async open(input) {
      if (input.session.transport.type !== 'relay.websocket') {
        throw new Error('The relay transport received a different session.');
      }
      const url = input.session.transport.url;
      let socket: WebSocket | null = null;

      const send = (payload: unknown) => {
        if (socket?.readyState === 1) {
          socket.send(JSON.stringify(payload));
        }
      };
      const lifecycle = createActor(setup({
        types: {
          events: {} as
            | { type: 'connect' }
            | { type: 'end' }
            | { type: 'dispose' }
            | { type: 'send'; payload: unknown }
            | { type: 'socket.event'; event: LiveTransportEvent }
        }
      }).createMachine({
        initial: 'idle',
        on: { dispose: '.disposed' },
        states: {
          idle: { on: { connect: 'connecting' } },
          connecting: { on: {
            end: {
              target: 'ending',
              actions: () => socket?.close(1000, 'end')
            },
            'socket.event': [
            {
              guard: ({ event }) => event.event.type === 'opened',
              target: 'open',
              actions: ({ event }) => input.onEvent(event.event)
            },
            {
              guard: ({ event }) => event.event.type === 'closed',
              target: 'closed',
              actions: ({ event }) => input.onEvent(event.event)
            },
            { actions: ({ event }) => input.onEvent(event.event) }
            ]
          } },
          open: { on: {
            send: { actions: ({ event }) => send(event.payload) },
            'socket.event': [
              {
                guard: ({ event }) => event.event.type === 'closed',
                target: 'closed',
                actions: ({ event }) => input.onEvent(event.event)
              },
              {
                guard: ({ event }) => event.event.type !== 'opened',
                actions: ({ event }) => input.onEvent(event.event)
              }
            ],
            end: {
              target: 'ending',
              actions: () => {
                send({ type: 'end' });
                socket?.close(1000, 'end');
              }
            },
            dispose: {
              target: 'disposed',
              actions: () => send({ type: 'end' })
            }
          } },
          ending: { on: { 'socket.event': {
            guard: ({ event }) => event.event.type === 'closed',
            target: 'closed',
            actions: ({ event }) => input.onEvent(event.event)
          } } },
          closed: {},
          disposed: {
            type: 'final',
            entry: () => {
              if (socket) {
                socket.onopen = null;
                socket.onmessage = null;
                socket.onerror = null;
                socket.onclose = null;
                socket.close(1000, 'Conversation ended');
                socket = null;
              }
            }
          }
        }
      })).start();

      return {
        provider: input.session.provider,
        usesPcmAudio: true,
        async connect() {
          if (!lifecycle.getSnapshot().matches('idle')) return;
          lifecycle.send({ type: 'connect' });
          socket = options.webSocketFactory
            ? options.webSocketFactory(url)
            : new WebSocket(url);
          socket.binaryType = 'arraybuffer';

          socket.onopen = () => {
            lifecycle.send({ type: 'socket.event', event: { type: 'opened' } });
          };
          socket.onmessage = (event: MessageEvent) => {
            if (typeof event.data === 'string') {
              lifecycle.send({ type: 'socket.event', event: {
                type: 'message',
                payload: new TextEncoder().encode(event.data)
              } });
            } else if (event.data instanceof ArrayBuffer) {
              lifecycle.send({ type: 'socket.event', event: {
                type: 'message',
                payload: new Uint8Array(event.data)
              } });
            } else if (event.data instanceof Blob) {
              void event.data.arrayBuffer().then((buffer) => {
                lifecycle.send({ type: 'socket.event', event: {
                  type: 'message', payload: new Uint8Array(buffer)
                } });
              });
            }
          };
          socket.onerror = () => {
            lifecycle.send({ type: 'socket.event', event: {
              type: 'failed',
              message: 'The live relay connection failed.',
              statusCode: null
            } });
          };
          socket.onclose = (event: CloseEvent) => {
            lifecycle.send({ type: 'socket.event', event: {
              type: 'closed',
              reason: event.reason || null
            } });
          };
        },
        sendAudio(pcm16: Uint8Array) {
          let binary = '';
          const chunkSize = 0x8000;
          for (let offset = 0; offset < pcm16.length; offset += chunkSize) {
            binary += String.fromCharCode(
              ...pcm16.subarray(offset, offset + chunkSize)
            );
          }
          lifecycle.send({ type: 'send', payload: {
            type: 'input_audio',
            audio: globalThis.btoa(binary)
          } });
        },
        sendVideo(video: Uint8Array, mimeType: string) {
          let binary = '';
          const chunkSize = 0x8000;
          for (let offset = 0; offset < video.length; offset += chunkSize) {
            binary += String.fromCharCode(
              ...video.subarray(offset, offset + chunkSize)
            );
          }
          lifecycle.send({ type: 'send', payload: {
            type: 'input_video',
            video: globalThis.btoa(binary),
            mimeType
          } });
        },
        sendText(text: string) {
          lifecycle.send({ type: 'send', payload: { type: 'input_text', text } });
        },
        sendToolResponse(response: LiveToolResponse) {
          lifecycle.send({
            type: 'send',
            payload: {
              type: 'tool_response',
              name: response.name,
              callId: response.callId,
              response: response.response
            }
          });
        },
        async interrupt() {
          lifecycle.send({ type: 'send', payload: { type: 'interrupt' } });
        },
        async end() {
          lifecycle.send({ type: 'end' });
        },
        close() {
          lifecycle.send({ type: 'dispose' });
        }
      };
    }
  };
}

export interface AwsBidirectionalInput {
  chunk: {
    bytes: Uint8Array;
  };
}

export interface AwsBidirectionalOutput {
  chunk?: {
    bytes?: Uint8Array;
  };
  internalServerException?: { message?: string };
  modelStreamErrorException?: {
    message?: string;
    originalStatusCode?: number;
    originalMessage?: string;
  };
  validationException?: { message?: string };
  throttlingException?: { message?: string };
  modelTimeoutException?: { message?: string };
  serviceUnavailableException?: { message?: string };
}

export interface AwsBedrockRuntimeClient {
  send(
    command: unknown,
    options: { abortSignal: AbortSignal }
  ): Promise<{ body: AsyncIterable<AwsBidirectionalOutput> }>;
  destroy?(): void;
}

export interface AwsBedrockRuntimeSdk {
  BedrockRuntimeClient: new (config: {
    region: string;
    credentials: {
      accessKeyId: string;
      secretAccessKey: string;
      sessionToken: string;
      expiration: Date;
    };
  }) => AwsBedrockRuntimeClient;
  InvokeModelWithBidirectionalStreamCommand: new (input: {
    modelId: string;
    body: AsyncIterable<AwsBidirectionalInput>;
  }) => unknown;
}

export interface AwsWebSocketTransportOptions {
  loadSdk?: () => Promise<AwsBedrockRuntimeSdk>;
  createId?: () => string;
}

export function createAwsWebSocketTransport(
  options: AwsWebSocketTransportOptions = {}
): LiveTransportAdapter {
  const loadSdk =
    options.loadSdk ??
    (async () => {
      const module = await import('@aws-sdk/client-bedrock-runtime');
      return module as unknown as AwsBedrockRuntimeSdk;
    });
  const createId = options.createId ?? (() => globalThis.crypto.randomUUID());

  return {
    async open(input) {
      if (input.session.transport.type !== 'aws.websocket') {
        throw new Error('The AWS transport received a different session.');
      }
      const transport = input.session.transport;
      const sdk = await loadSdk();
      const client = new sdk.BedrockRuntimeClient({
        region: transport.region,
        credentials: {
          accessKeyId: transport.credentials.accessKeyId,
          secretAccessKey: transport.credentials.secretAccessKey,
          sessionToken: transport.credentials.sessionToken,
          expiration: new Date(transport.credentials.expiresAt)
        }
      });

      const encoder = new TextEncoder();
      let streamController: ReadableStreamDefaultController<AwsBidirectionalInput> | undefined;
      const readable = new ReadableStream<AwsBidirectionalInput>({
        start(controller) { streamController = controller; },
        cancel() { streamController = undefined; }
      });
      const inputBody: AsyncIterable<AwsBidirectionalInput> = {
        async *[Symbol.asyncIterator]() {
          const reader = readable.getReader();
          try {
            for (;;) {
              const result = await reader.read();
              if (result.done) return;
              yield result.value;
            }
          } finally {
            reader.releaseLock();
          }
        }
      };

      const enqueue = (event: unknown) => {
        streamController?.enqueue({ chunk: { bytes: encoder.encode(JSON.stringify(event)) } });
      };

      const promptName = createId();
      const initialAudioContentName = createId();
      const startAudioContent = (audioContentName: string) => {
        enqueue({
          event: {
            contentStart: {
              promptName,
              contentName: audioContentName,
              type: 'AUDIO',
              interactive: true,
              role: 'USER',
              audioInputConfiguration: {
                audioType: 'SPEECH',
                encoding: 'base64',
                mediaType: 'audio/lpcm',
                sampleRateHertz: AWS_INPUT_AUDIO_SAMPLE_RATE,
                sampleSizeBits: 16,
                channelCount: 1
              }
            }
          }
        });
      };

      enqueue({
        event: {
          sessionStart: {
            inferenceConfiguration: {
              maxTokens: 1024,
              topP: 0.9,
              temperature: 0.7
            },
            turnDetectionConfiguration: {
              endpointingSensitivity: 'HIGH'
            }
          }
        }
      });
      enqueue({
        event: {
          promptStart: {
            promptName,
            textOutputConfiguration: { mediaType: 'text/plain' },
            audioOutputConfiguration: {
              audioType: 'SPEECH',
              encoding: 'base64',
              mediaType: 'audio/lpcm',
              sampleRateHertz: LIVE_AUDIO_SAMPLE_RATE,
              sampleSizeBits: 16,
              channelCount: 1,
              voiceId: 'tiffany'
            },
            toolUseOutputConfiguration: {
              mediaType: 'application/json'
            },
            toolConfiguration: {
              tools: [
                {
                  toolSpec: {
                    name: FEEDBACK_TOOL_NAME,
                    description: FEEDBACK_TOOL_DESCRIPTION,
                    inputSchema: {
                      json: JSON.stringify(FEEDBACK_TOOL_PARAMETERS)
                    }
                  }
                },
                ...['save_artifact', 'update_artifact'].map((name) => ({
                  toolSpec: {
                    name,
                    description: name === 'save_artifact'
                      ? 'Create a new UTF-8 artifact in this conversation’s working folder when requested. Report success only when the tool succeeds.'
                      : 'Replace the text of an existing artifact in this conversation when requested. Use its exact filename. Report success only when the tool succeeds.',
                    inputSchema: {
                      json: JSON.stringify({
                        type: 'object',
                        properties: { filename: { type: 'string' }, content: { type: 'string' } },
                        required: ['filename', 'content']
                      })
                    }
                  }
                }))
              ],
              toolChoice: { auto: {} }
            }
          }
        }
      });

      const systemContentName = createId();
      const systemInstructions =
        transport.systemInstructions?.trim() || 'You are a helpful assistant.';
      enqueue({
        event: {
          contentStart: {
            promptName,
            contentName: systemContentName,
            type: 'TEXT',
            interactive: false,
            role: 'SYSTEM',
            textInputConfiguration: { mediaType: 'text/plain' }
          }
        }
      });
      enqueue({
        event: {
          textInput: {
            promptName,
            contentName: systemContentName,
            content: systemInstructions
          }
        }
      });
      enqueue({
        event: {
          contentEnd: {
            promptName,
            contentName: systemContentName
          }
        }
      });
      startAudioContent(initialAudioContentName);

      const command = new sdk.InvokeModelWithBidirectionalStreamCommand({
        modelId: transport.modelId,
        body: inputBody
      });
      const streamAbortController = new AbortController();
      const lifecycle = createActor(setup({
        types: {
          context: {} as { audioContentName: string },
          events: {} as
            | { type: 'connect' }
            | { type: 'end' }
            | { type: 'dispose' }
            | { type: 'interrupt'; nextAudioContentName: string }
            | { type: 'audio'; content: string }
            | { type: 'text'; contentName: string; content: string }
            | { type: 'stream.event'; event: LiveTransportEvent }
        },
        actions: {
          reportStreamEvent: (_, { event }: { event: LiveTransportEvent }) => input.onEvent(event)
        }
      }).createMachine({
        context: { audioContentName: initialAudioContentName },
        initial: 'idle',
        on: { dispose: '.disposed' },
        states: {
          idle: { on: { connect: 'running.connecting' } },
          running: {
            initial: 'connecting',
            on: {
              'stream.event': [
                {
                  guard: ({ event }) => event.event.type === 'closed',
                  target: 'closed',
                  actions: { type: 'reportStreamEvent', params: ({ event }) => ({ event: event.event }) }
                },
                { actions: { type: 'reportStreamEvent', params: ({ event }) => ({ event: event.event }) } }
              ],
              end: {
                target: '.ending',
                actions: ({ context }) => {
                  enqueue({ event: { contentEnd: { promptName, contentName: context.audioContentName } } });
                  enqueue({ event: { promptEnd: { promptName } } });
                  enqueue({ event: { sessionEnd: {} } });
                  streamController?.close();
                  streamController = undefined;
                }
              }
            },
            states: {
              connecting: { on: { 'stream.event': [
                {
                  guard: ({ event }) => event.event.type === 'opened',
                  target: 'streaming',
                  actions: { type: 'reportStreamEvent', params: ({ event }) => ({ event: event.event }) }
                }
              ] } },
              streaming: {
                on: {
                  audio: {
                    actions: ({ context, event }) => enqueue({
                      event: { audioInput: { promptName, contentName: context.audioContentName, content: event.content } }
                    })
                  },
                  text: {
                    actions: ({ event: { contentName, content } }) => {
                      enqueue({ event: { contentStart: {
                        promptName,
                        contentName,
                        type: 'TEXT',
                        interactive: true,
                        role: 'USER',
                        textInputConfiguration: { mediaType: 'text/plain' }
                      } } });
                      enqueue({ event: { textInput: { promptName, contentName, content } } });
                      enqueue({ event: { contentEnd: { promptName, contentName } } });
                    }
                  },
                  interrupt: {
                    actions: [
                      ({ context, event }) => {
                        enqueue({ event: { contentEnd: { promptName, contentName: context.audioContentName } } });
                        startAudioContent(event.nextAudioContentName);
                      },
                      assign({ audioContentName: ({ event }) => event.nextAudioContentName })
                    ]
                  }
                }
              },
              ending: { on: {
                // ! The terminal protocol frames must be queued exactly once.
                end: {}
              } }
            }
          },
          closed: {},
          disposed: {
            type: 'final',
            entry: () => {
              streamController?.close();
              streamController = undefined;
              streamAbortController.abort();
              client.destroy?.();
            }
          }
        }
      })).start();

      return {
        provider: input.session.provider,
        usesPcmAudio: true,
        async connect() {
          if (!lifecycle.getSnapshot().matches('idle')) return;
          lifecycle.send({ type: 'connect' });
          try {
            const response = await client.send(command, {
              abortSignal: streamAbortController.signal
            });
            if (lifecycle.getSnapshot().status === 'done') return;
            lifecycle.send({ type: 'stream.event', event: { type: 'opened' } });

            for await (const output of response.body) {
              if (lifecycle.getSnapshot().status === 'done') break;
              if (output.chunk?.bytes) {
                lifecycle.send({ type: 'stream.event', event: {
                  type: 'message',
                  payload: output.chunk.bytes
                } });
                continue;
              }

              const exception =
                output.throttlingException ??
                output.serviceUnavailableException ??
                output.modelTimeoutException ??
                output.internalServerException ??
                output.validationException ??
                output.modelStreamErrorException;
              if (exception) {
                const originalMessage =
                  'originalMessage' in exception
                    ? exception.originalMessage
                    : undefined;
                lifecycle.send({ type: 'stream.event', event: {
                  type: 'failed',
                  message:
                    (typeof originalMessage === 'string' &&
                      originalMessage) ||
                    exception.message ||
                    'The AWS live provider reported an error.',
                  statusCode: output.throttlingException
                    ? 429
                    : output.validationException
                      ? 400
                      : typeof output.modelStreamErrorException
                            ?.originalStatusCode === 'number'
                        ? output.modelStreamErrorException
                            .originalStatusCode
                        : null
                } });
              }
            }

            lifecycle.send({ type: 'stream.event', event: { type: 'closed', reason: null } });
          } catch (error) {
            const record =
              typeof error === 'object' && error !== null
                ? (error as {
                    name?: unknown;
                    message?: unknown;
                    $metadata?: { httpStatusCode?: unknown };
                  })
                : null;
            const name =
              typeof record?.name === 'string' ? record.name : '';
            const metadataStatus = record?.$metadata?.httpStatusCode;
            lifecycle.send({ type: 'stream.event', event: {
              type: 'failed',
              message:
                typeof record?.message === 'string'
                  ? record.message
                  : null,
              statusCode:
                typeof metadataStatus === 'number'
                  ? metadataStatus
                  : /throttl/i.test(name)
                    ? 429
                    : null
            } });
          }
        },
        sendAudio(pcm16: Uint8Array) {
          let binary = '';
          const chunkSize = 0x8000;
          for (let offset = 0; offset < pcm16.length; offset += chunkSize) {
            binary += String.fromCharCode(
              ...pcm16.subarray(offset, offset + chunkSize)
            );
          }
          lifecycle.send({ type: 'audio', content: globalThis.btoa(binary) });
        },
        sendText(text: string) {
          lifecycle.send({ type: 'text', contentName: createId(), content: text });
        },
        sendToolResponse(response: LiveToolResponse) {
          enqueue({
            event: {
              toolResult: {
                promptName,
                contentName: response.contentId ?? response.callId,
                toolUseId: response.callId,
                content: JSON.stringify(response.response)
              }
            }
          });
        },
        async interrupt() {
          lifecycle.send({ type: 'interrupt', nextAudioContentName: createId() });
        },
        async end() {
          lifecycle.send({ type: 'end' });
        },
        close() {
          lifecycle.send({ type: 'dispose' });
        }
      };
    }
  };
}

export interface WebRtcTransportOptions {
  peerConnectionFactory?: () => RTCPeerConnection;
  audioElementFactory?: () => HTMLAudioElement;
  iceGatheringTimeoutMs?: number;
}

export async function prepareWebRtcSession(
  mediaStream: MediaStream,
  options: WebRtcTransportOptions = {}
): Promise<PreparedWebRtcSession> {
  const peerConnection = options.peerConnectionFactory
    ? options.peerConnectionFactory()
    : new RTCPeerConnection();
  const audioElementFactory =
    options.audioElementFactory ?? (() => new Audio());
  const dataChannel = peerConnection.createDataChannel('oai-events');

  for (const track of mediaStream.getAudioTracks()) {
    peerConnection.addTrack(track, mediaStream);
  }

  let sdpOffer: string | undefined;
  try {
    const offer = await peerConnection.createOffer();
    await peerConnection.setLocalDescription(offer);

    if (peerConnection.iceGatheringState !== 'complete') {
      await new Promise<void>((resolve) => {
        let timeout: ReturnType<typeof setTimeout>;
        const finish = () => {
          clearTimeout(timeout);
          peerConnection.removeEventListener(
            'icegatheringstatechange',
            handleStateChange
          );
          resolve();
        };
        const handleStateChange = () => {
          if (peerConnection.iceGatheringState === 'complete') {
            finish();
          }
        };
        timeout = setTimeout(
          finish,
          options.iceGatheringTimeoutMs ?? 2_000
        );
        peerConnection.addEventListener(
          'icegatheringstatechange',
          handleStateChange
        );
      });
    }

    sdpOffer = peerConnection.localDescription?.sdp ?? offer.sdp;
  } catch (error) {
    dataChannel.close();
    peerConnection.close();
    throw error;
  }

  if (!sdpOffer) {
    dataChannel.close();
    peerConnection.close();
    throw new Error('The browser did not create a WebRTC offer.');
  }

  return {
    offer: sdpOffer,
    async open({ sdpAnswer, provider, onEvent }) {
      if (peerConnection.signalingState === 'closed') {
        throw new Error('The prepared WebRTC connection is closed.');
      }
      let audioElement: HTMLAudioElement | null = null;

      const send = (payload: unknown) => {
        if (dataChannel.readyState === 'open') {
          dataChannel.send(JSON.stringify(payload));
        }
      };
      const lifecycle = createActor(setup({
        types: {
          events: {} as
            | { type: 'connect' }
            | { type: 'opened' }
            | { type: 'dispose' }
            | { type: 'interrupt' }
            | { type: 'text'; content: string }
            | { type: 'closed'; reason: string | null }
            | { type: 'message'; payload: Uint8Array }
            | { type: 'track'; stream: MediaStream }
            | { type: 'audio-started' }
            | { type: 'playback.failed'; message: string }
        },
        actions: {
          reportClosed: (_, { reason }: { reason: string | null }) => onEvent({ type: 'closed', reason }),
          sendEnd: () => send({ type: 'end' })
        }
      }).createMachine({
        initial: 'prepared',
        on: { dispose: '.disposed' },
        states: {
          prepared: { on: { connect: 'connectedLifetime' } },
          connectedLifetime: {
            initial: 'connecting',
            on: {
              closed: {
                target: 'closed',
                actions: { type: 'reportClosed', params: ({ event }) => ({ reason: event.reason }) }
              },
              dispose: { target: 'disposed', actions: 'sendEnd' },
              message: { actions: ({ event }) => onEvent(event) },
              'audio-started': { actions: ({ event }) => onEvent(event) },
              'playback.failed': {
                actions: ({ event }) => onEvent({
                  type: 'failed', message: event.message, statusCode: null
                })
              },
              track: { actions: ({ event, self }) => {
                const element = audioElement ??= audioElementFactory();
                element.autoplay = true;
                element.srcObject = event.stream;
                element.onplaying = () => {
                  self.send({ type: 'audio-started' });
                };
                void element.play().catch((error: unknown) => {
                  self.send({
                    type: 'playback.failed',
                    message: error instanceof Error ? error.message : 'WebRTC audio playback failed.'
                  });
                });
              } }
            },
            states: {
              connecting: { on: { opened: 'open' } },
              open: {
                entry: () => onEvent({ type: 'opened' }),
                initial: 'playing',
                on: {
                  text: { actions: ({ event }) => send({ type: 'input_text', text: event.content }) }
                },
                states: {
                  playing: { on: { interrupt: 'interrupted' } },
                  interrupted: {
                    entry: () => {
                      send({ type: 'interrupt' });
                      if (audioElement) audioElement.muted = true;
                    },
                    exit: () => { if (audioElement) audioElement.muted = false; },
                    after: { 250: 'playing' },
                    on: { interrupt: { target: 'interrupted', reenter: true } }
                  }
                }
              }
            }
          },
          closed: {},
          disposed: {
            type: 'final',
            entry: () => {
              dataChannel.onopen = null;
              dataChannel.onclose = null;
              dataChannel.onmessage = null;
              peerConnection.onconnectionstatechange = null;
              peerConnection.ontrack = null;
              dataChannel.close();
              peerConnection.close();
              if (audioElement) {
                audioElement.onplaying = null;
                audioElement.pause();
                audioElement.srcObject = null;
              }
            }
          }
        }
      })).start();

      dataChannel.onopen = () => lifecycle.send({ type: 'opened' });
      dataChannel.onclose = () => lifecycle.send({ type: 'closed', reason: null });
      dataChannel.onmessage = (event: MessageEvent) => {
        if (typeof event.data === 'string') {
          lifecycle.send({
            type: 'message',
            payload: new TextEncoder().encode(event.data)
          });
        } else if (event.data instanceof ArrayBuffer) {
          lifecycle.send({
            type: 'message',
            payload: new Uint8Array(event.data)
          });
        } else if (event.data instanceof Blob) {
          void event.data.arrayBuffer().then((buffer) => {
            lifecycle.send({
                type: 'message',
                payload: new Uint8Array(buffer)
            });
          });
        }
      };

      peerConnection.onconnectionstatechange = () => {
        if (peerConnection.connectionState === 'connected') {
          lifecycle.send({ type: 'opened' });
        }
        if (
          peerConnection.connectionState === 'failed' ||
          peerConnection.connectionState === 'disconnected'
        ) {
          lifecycle.send({ type: 'closed', reason: 'The WebRTC connection was lost.' });
        }
        if (peerConnection.connectionState === 'closed') {
          lifecycle.send({ type: 'closed', reason: null });
        }
      };

      peerConnection.ontrack = (event: RTCTrackEvent) => {
        lifecycle.send({
          type: 'track',
          stream: event.streams[0] ?? new MediaStream([event.track])
        });
      };

      return {
        provider,
        usesPcmAudio: false,
        async connect() {
          if (!lifecycle.getSnapshot().matches('prepared')) return;
          lifecycle.send({ type: 'connect' });
          await peerConnection.setRemoteDescription({
            type: 'answer',
            sdp: sdpAnswer
          });
          if (
            dataChannel.readyState === 'open' ||
            peerConnection.connectionState === 'connected'
          ) {
            lifecycle.send({ type: 'opened' });
          }
        },
        sendAudio() {
          // * WebRTC sends microphone audio on the media track.
        },
        sendText(text: string) {
          lifecycle.send({ type: 'text', content: text });
        },
        sendToolResponse(response: LiveToolResponse) {
          send({
            type: 'conversation.item.create',
            item: {
              type: 'function_call_output',
              call_id: response.callId,
              output: JSON.stringify(response.response)
            }
          });
          send({ type: 'response.create' });
        },
        async interrupt() {
          lifecycle.send({ type: 'interrupt' });
        },
        async end() {
          lifecycle.send({ type: 'dispose' });
        },
        close() {
          lifecycle.send({ type: 'dispose' });
        }
      };
    },
    close() {
      dataChannel.close();
      peerConnection.close();
    }
  };
}

export interface LiveTransportConnectorOptions {
  relay?: RelayWebSocketTransportOptions;
  aws?: AwsWebSocketTransportOptions;
  webRtc?: WebRtcTransportOptions;
}

export function createLiveTransportConnector(
  options: LiveTransportConnectorOptions = {}
): LiveTransportAdapter {
  const relay = createRelayWebSocketTransport(options.relay);
  const aws = createAwsWebSocketTransport(options.aws);

  return {
    async open(input) {
      if (input.session.transport.type === 'relay.websocket') {
        return relay.open(input);
      }
      if (input.session.transport.type === 'aws.websocket') {
        return aws.open(input);
      }
      if (!input.webRtcPreparation) {
        throw new Error('The WebRTC session has no prepared SDP offer.');
      }
      return input.webRtcPreparation.open({
        sdpAnswer: input.session.transport.sdpAnswer,
        provider: input.session.provider,
        onEvent: input.onEvent
      });
    }
  };
}

export type LiveSessionResult =
  | { kind: 'created'; session: LiveSessionResponse }
  | {
      kind: 'failed';
      error: LiveError;
      provider: LiveProvider | null;
    };

export interface LiveConversationPorts {
  getUserMedia(constraints: MediaStreamConstraints): Promise<MediaStream>;
  getDisplayMedia?(
    constraints: DisplayMediaStreamOptions
  ): Promise<MediaStream>;
  createVideoElement?(): HTMLVideoElement;
  createCanvasElement?(): HTMLCanvasElement;
  createAudioContext(): AudioContext;
  prepareWebRtcSession(mediaStream: MediaStream): Promise<PreparedWebRtcSession>;
  createLiveSession(input: {
    userId: string;
    request: LiveSessionRequest;
    signal?: AbortSignal;
  }): Promise<LiveSessionResult>;
  openTransport(
    input: LiveTransportOpenInput
  ): Promise<LiveTransportConnection>;
  saveConversation(record: ConversationRecord): Promise<void>;
  now(): number;
}

export interface BrowserLiveConversationPortOptions {
  fetch?: typeof fetch;
  now?: () => number;
  transport?: LiveTransportConnectorOptions;
  conversationStore?: ConversationStore;
  saveConversation?: (
    record: ConversationRecord
  ) => Promise<void>;
}

export function createBrowserLiveConversationPorts(
  options: BrowserLiveConversationPortOptions = {}
): LiveConversationPorts {
  const fetchImpl =
    options.fetch ??
    ((input: RequestInfo | URL, init?: RequestInit) =>
      globalThis.fetch(input, init));
  const transport = createLiveTransportConnector(options.transport);
  const conversationStore =
    options.conversationStore ?? new ManagedConversationStore();

  return {
    getUserMedia(constraints) {
      return navigator.mediaDevices.getUserMedia(constraints);
    },
    getDisplayMedia(constraints) {
      return navigator.mediaDevices.getDisplayMedia(constraints);
    },
    createVideoElement() {
      return document.createElement('video');
    },
    createCanvasElement() {
      return document.createElement('canvas');
    },
    createAudioContext() {
      return getSharedAudioContext();
    },
    prepareWebRtcSession(mediaStream) {
      return prepareWebRtcSession(
        mediaStream,
        options.transport?.webRtc
      );
    },
    async createLiveSession({ userId, request, signal }) {
      const body: LiveSessionRequestedRequest = {
        type: 'live.session.requested',
        payload: request
      };

      try {
        const response = await fetchImpl(
          `/user/${encodeURIComponent(userId)}/transition`,
          {
            method: 'POST',
            headers: {
              accept: 'application/json',
              'content-type': 'application/json'
            },
            body: JSON.stringify(body),
            ...(signal ? { signal } : {})
          }
        );
        const responseText = await response.text();
        let responseBody: unknown = null;
        if (responseText.length > 0) {
          try {
            responseBody = JSON.parse(responseText);
          } catch {
            responseBody = null;
          }
        }

        const bodyRecord =
          typeof responseBody === 'object' &&
          responseBody !== null &&
          !Array.isArray(responseBody)
            ? (responseBody as Record<string, unknown>)
            : null;
        const payload =
          bodyRecord &&
          typeof bodyRecord.payload === 'object' &&
          bodyRecord.payload !== null &&
          !Array.isArray(bodyRecord.payload)
            ? (bodyRecord.payload as Record<string, unknown>)
            : null;

        if (
          response.ok &&
          bodyRecord?.type === 'live.session.created' &&
          payload
        ) {
          const sessionId = payload.sessionId;
          const provider = payload.provider;
          const transportValue = payload.transport;
          const validProvider =
            provider === 'vertex-gemini' ||
            provider === 'amazon-nova-sonic' ||
            provider === 'azure-gpt-live';

          if (
            typeof sessionId === 'string' &&
            validProvider &&
            typeof transportValue === 'object' &&
            transportValue !== null &&
            !Array.isArray(transportValue)
          ) {
            const transportRecord = transportValue as Record<
              string,
              unknown
            >;

            if (
              transportRecord.type === 'relay.websocket' &&
              typeof transportRecord.url === 'string'
            ) {
              return {
                kind: 'created',
                session: {
                  sessionId,
                  provider,
                  transport: {
                    type: 'relay.websocket',
                    url: transportRecord.url
                  }
                }
              };
            }

            if (
              transportRecord.type === 'aws.websocket' &&
              typeof transportRecord.region === 'string' &&
              typeof transportRecord.modelId === 'string'
            ) {
              const credentialsValue = transportRecord.credentials;
              if (
                typeof credentialsValue === 'object' &&
                credentialsValue !== null &&
                !Array.isArray(credentialsValue)
              ) {
                const credentials = credentialsValue as Record<
                  string,
                  unknown
                >;
                if (
                  typeof credentials.accessKeyId === 'string' &&
                  typeof credentials.secretAccessKey === 'string' &&
                  typeof credentials.sessionToken === 'string' &&
                  typeof credentials.expiresAt === 'string'
                ) {
                  return {
                    kind: 'created',
                    session: {
                      sessionId,
                      provider,
                      transport: {
                        type: 'aws.websocket',
                        region: transportRecord.region,
                        modelId: transportRecord.modelId,
                        ...(typeof transportRecord.systemInstructions ===
                        'string'
                          ? {
                              systemInstructions:
                                transportRecord.systemInstructions
                            }
                          : {}),
                        credentials: {
                          accessKeyId: credentials.accessKeyId,
                          secretAccessKey: credentials.secretAccessKey,
                          sessionToken: credentials.sessionToken,
                          expiresAt: credentials.expiresAt
                        }
                      }
                    }
                  };
                }
              }
            }

            if (
              transportRecord.type === 'webrtc' &&
              typeof transportRecord.sdpAnswer === 'string'
            ) {
              return {
                kind: 'created',
                session: {
                  sessionId,
                  provider,
                  transport: {
                    type: 'webrtc',
                    sdpAnswer: transportRecord.sdpAnswer
                  }
                }
              };
            }
          }
        }

        const errorValue = payload?.error;
        if (
          typeof errorValue === 'object' &&
          errorValue !== null &&
          !Array.isArray(errorValue)
        ) {
          const errorRecord = errorValue as Record<string, unknown>;
          if (
            typeof errorRecord.code === 'string' &&
            typeof errorRecord.message === 'string' &&
            typeof errorRecord.retryable === 'boolean'
          ) {
            const providerValue =
              payload?.provider ?? bodyRecord?.provider;
            const provider =
              providerValue === 'vertex-gemini' ||
              providerValue === 'amazon-nova-sonic' ||
              providerValue === 'azure-gpt-live'
                ? providerValue
                : null;
            return {
              kind: 'failed',
              error: {
                code: errorRecord.code,
                message: errorRecord.message,
                retryable: errorRecord.retryable
              },
              provider
            };
          }
        }

        const retryable =
          response.status === 429 ||
          response.status === 408 ||
          response.status >= 500;
        return {
          kind: 'failed',
          error: {
            code: response.ok
              ? 'invalid_live_session_response'
              : 'live_session_request_failed',
            message:
              responseText.length > 0
                ? `Live session request returned HTTP ${response.status}: ${responseText}`
                : `Live session request returned HTTP ${response.status}.`,
            retryable
          },
          provider: null
        };
      } catch (error) {
        return {
          kind: 'failed',
          error: {
            code: 'network_error',
            message:
              error instanceof Error
                ? error.message
                : 'The live session request failed.',
            retryable: true
          },
          provider: null
        };
      }
    },
    openTransport(input) {
      return transport.open(input);
    },
    saveConversation(record) {
      return options.saveConversation
        ? options.saveConversation(record)
        : conversationStore.save(record);
    },
    now() {
      return options.now?.() ?? Date.now();
    }
  };
}

export const browserLiveConversationPorts =
  createBrowserLiveConversationPorts();

export interface LiveConversationCoordinatorInput {
  userId: string;
  ports: LiveConversationPorts;
}

export interface LiveConversationCoordinatorContext {
  userId: string;
  ports: LiveConversationPorts;
  actor: ActorRefFrom<typeof liveConversationMachine> | null;
  liveSnapshot: SnapshotFrom<typeof liveConversationMachine> | null;
}

export type LiveConversationCoordinatorEvent =
  | { type: 'open' }
  | { type: 'continue'; conversation: ConversationRecord }
  | {
      type: 'live.snapshot';
      actor: ActorRefFrom<typeof liveConversationMachine>;
      snapshot: SnapshotFrom<typeof liveConversationMachine>;
    }
  | { type: 'dismiss' }
  | { type: 'tool.response.submitted'; response: LiveToolResponse }
  | { type: 'folder.shared'; shareIdentifier: string }
  | { type: 'session.ended' };

function liveSnapshotIsActive(
  snapshot: SnapshotFrom<typeof liveConversationMachine>
): boolean {
  switch (snapshot.value) {
    case 'requestingPermission':
    case 'creatingSession':
    case 'connecting':
    case 'listening':
    case 'thinking':
    case 'speaking':
    case 'reconnecting':
      return true;
    case 'idle':
    case 'failed':
    case 'ended':
      return false;
    default:
      return false;
  }
}

function liveSnapshotIsTerminal(
  snapshot: SnapshotFrom<typeof liveConversationMachine>
): boolean {
  return snapshot.matches('failed') || snapshot.matches('ended');
}

export const liveConversationCoordinatorMachine = setup({
  types: {
    context: {} as LiveConversationCoordinatorContext,
    input: {} as LiveConversationCoordinatorInput,
    events: {} as LiveConversationCoordinatorEvent
  },
  actors: {
    liveConversation: liveConversationMachine
  },
  guards: {
    isChildActive: ({ context }) =>
      context.liveSnapshot
        ? liveSnapshotIsActive(context.liveSnapshot)
        : false,
    isCurrentActor: ({ context, event }) =>
      event.type === 'live.snapshot' &&
      event.actor === context.actor,
    isCurrentActorActive: ({ context, event }) =>
      event.type === 'live.snapshot' &&
      event.actor === context.actor &&
      liveSnapshotIsActive(event.snapshot),
    isCurrentActorTerminal: ({ context, event }) =>
      event.type === 'live.snapshot' &&
      event.actor === context.actor &&
      liveSnapshotIsTerminal(event.snapshot),
    isSameConversation: ({ context, event }) =>
      event.type === 'continue' &&
      context.liveSnapshot !== null &&
      liveSnapshotIsActive(context.liveSnapshot) &&
      liveConversationID(context.liveSnapshot) === event.conversation.id
  },
  actions: {
    startNew: assign(({ context, event, spawn }) => {
      const savedConversation = event.type === 'continue' ? event.conversation : undefined;
      const actor = spawn('liveConversation', {
        input: {
          userId: context.userId,
          ports: context.ports,
          savedConversation,
          initialContext: savedConversation ? conversationContextText(savedConversation) : undefined
        }
      });
      return {
        actor,
        liveSnapshot: actor.getSnapshot()
      };
    }),
    subscribeToActor: ({ context, self }) => {
      const actor = context.actor;
      if (!actor) return;
      actor.subscribe((snapshot) => {
        self.send({
          type: 'live.snapshot',
          actor,
          snapshot
        });
      });
    },
    startSpawned: ({ context }) => {
      context.actor?.send({ type: 'conversation.start' });
    },
    restart: ({ context }) => {
      context.actor?.send({ type: 'conversation.start' });
    },
    endCurrent: enqueueActions(({ context, enqueue }) => {
      if (!context.actor) return;
      enqueue.sendTo(context.actor, {
        type: 'conversation.end'
      });
      enqueue.stopChild(context.actor);
    }),
    stopCurrent: enqueueActions(({ context, enqueue }) => {
      if (!context.actor) return;
      enqueue.stopChild(context.actor);
    }),
    clearActor: assign({
      actor: null,
      liveSnapshot: null
    }),
    recordSnapshot: assign({
      liveSnapshot: ({ context, event }) =>
        event.type === 'live.snapshot' &&
        event.actor === context.actor
          ? event.snapshot
          : context.liveSnapshot
    })
  }
}).createMachine({
  id: 'liveConversationCoordinator',
  context: ({ input }) => ({
    userId: input.userId,
    ports: input.ports,
    actor: null,
    liveSnapshot: null
  }),
  initial: 'idle',
  on: {
    'session.ended': {
      target: '.idle',
      actions: ['endCurrent', 'clearActor']
    },
    'folder.shared': {
      actions: ({ context, event }) => context.actor?.send(event)
    },
    'tool.response.submitted': {
      actions: ({ context, event }) => {
        context.actor?.send({
          type: 'tool.responseSubmitted',
          response: event.response
        });
      }
    }
  },
  states: {
    idle: {
      on: {
        open: {
          target: 'ongoing',
          actions: ['startNew', 'startSpawned', 'subscribeToActor']
        },
        continue: {
          target: 'ongoing',
          actions: ['startNew', 'startSpawned', 'subscribeToActor']
        }
      }
    },
    ongoing: {
      on: {
        open: [
          {
            guard: 'isChildActive',
            target: 'ongoing'
          },
          {
            target: 'ongoing',
            actions: 'restart'
          }
        ],
        continue: [
          {
            guard: 'isSameConversation',
            target: 'ongoing'
          },
          {
            target: 'ongoing',
            actions: [
              'endCurrent',
              'startNew',
              'startSpawned',
              'subscribeToActor'
            ]
          }
        ],
        'live.snapshot': [
          {
            guard: 'isCurrentActorActive',
            target: 'ongoing',
            actions: 'recordSnapshot'
          },
          {
            guard: 'isCurrentActorTerminal',
            target: 'ended',
            actions: 'recordSnapshot'
          },
          {
            guard: 'isCurrentActor',
            target: 'ongoing',
            actions: 'recordSnapshot'
          }
        ]
      }
    },
    ended: {
      on: {
        open: {
          target: 'ongoing',
          actions: 'restart'
        },
        continue: {
          target: 'ongoing',
          actions: [
            'endCurrent',
            'startNew',
            'startSpawned',
            'subscribeToActor'
          ]
        },
        'live.snapshot': [
          {
            guard: 'isCurrentActorActive',
            target: 'ongoing',
            actions: 'recordSnapshot'
          },
          {
            guard: 'isCurrentActorTerminal',
            target: 'ended',
            actions: 'recordSnapshot'
          },
          {
            guard: 'isCurrentActor',
            target: 'ended',
            actions: 'recordSnapshot'
          }
        ],
        dismiss: {
          target: 'idle',
          actions: ['stopCurrent', 'clearActor']
        }
      }
    }
  }
});