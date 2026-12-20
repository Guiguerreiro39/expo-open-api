/**
 * Shared streaming Server-Sent Events (SSE) block parser and `ReadableStream` consumer.
 *
 * Designed for request-driven SSE endpoints (such as `POST` streaming responses) where
 * callers hold a `ReadableStreamDefaultReader<Uint8Array>` from `fetch` / `expo/fetch`.
 */

export interface SseEvent {
  readonly event: string;
  readonly data: string;
  readonly id?: string;
  readonly retry?: number;
}

export interface ConsumeSseStreamOptions {
  readonly onEvent: (event: SseEvent) => void | Promise<void>;
  readonly isTerminalEvent?: (event: SseEvent) => boolean;
  readonly onUnexpectedEof?: () => void | Promise<void>;
  readonly signal?: AbortSignal;
}

const DEFAULT_TERMINAL_CHECK = (event: SseEvent): boolean => event.event === "done";
const ASCII_DIGITS_RE = /^\d+$/;

/**
 * Parses a single SSE event block into an {@link SseEvent}.
 *
 * Returns `null` when the block contains no `data:` field (for example empty or comment-only
 * keepalive blocks).
 */
export function parseSseBlock(block: string): SseEvent | null {
  if (block.length === 0) {
    return null;
  }

  const lines = block.replace(/\r\n?/g, "\n").split("\n");
  let eventName = "";
  const dataLines: string[] = [];
  let id: string | undefined;
  let retry: number | undefined;

  for (const line of lines) {
    if (line.length === 0 || line.startsWith(":")) {
      continue;
    }

    const colonIndex = line.indexOf(":");
    const field = colonIndex === -1 ? line : line.slice(0, colonIndex);
    let value = colonIndex === -1 ? "" : line.slice(colonIndex + 1);
    if (value.startsWith(" ")) {
      value = value.slice(1);
    }

    switch (field) {
      case "event":
        eventName = value;
        break;
      case "data":
        dataLines.push(value);
        break;
      case "id":
        if (!value.includes("\0")) {
          id = value;
        }
        break;
      case "retry":
        if (ASCII_DIGITS_RE.test(value)) {
          const parsedRetry = Number.parseInt(value, 10);
          if (Number.isSafeInteger(parsedRetry)) {
            retry = parsedRetry;
          }
        }
        break;
      default:
        break;
    }
  }

  if (dataLines.length === 0) {
    return null;
  }

  return {
    event: eventName.length > 0 ? eventName : "message",
    data: dataLines.join("\n"),
    ...(id !== undefined ? { id } : {}),
    ...(retry !== undefined ? { retry } : {}),
  };
}

/**
 * Consumes an SSE byte stream from a `ReadableStreamDefaultReader<Uint8Array>`, normalizing
 * `\r\n` and `\r` line endings across arbitrary chunk boundaries before splitting event blocks.
 */
export async function consumeSseStream(
  reader: ReadableStreamDefaultReader<Uint8Array>,
  options: ConsumeSseStreamOptions,
): Promise<void> {
  const { onEvent, isTerminalEvent = DEFAULT_TERMINAL_CHECK, onUnexpectedEof, signal } = options;

  const decoder = new TextDecoder();
  let buffer = "";
  let pendingCarriageReturn = false;
  let terminated = false;

  const appendText = (rawText: string, isFinal: boolean): void => {
    if (!isFinal && rawText.length === 0) {
      return;
    }

    let text = rawText;

    if (pendingCarriageReturn) {
      pendingCarriageReturn = false;
      if (text.startsWith("\n")) {
        buffer += "\n";
        text = text.slice(1);
      } else {
        buffer += "\n";
      }
    }

    if (!isFinal && text.endsWith("\r")) {
      pendingCarriageReturn = true;
      text = text.slice(0, -1);
    }

    if (text.length > 0) {
      buffer += text.replace(/\r\n?/g, "\n");
    }
  };

  const dispatchBlock = async (block: string): Promise<void> => {
    if (terminated || signal?.aborted) {
      return;
    }

    const event = parseSseBlock(block);
    if (!event) {
      return;
    }

    await onEvent(event);
    if (isTerminalEvent(event)) {
      terminated = true;
    }
  };

  const drainCompleteBlocks = async (): Promise<void> => {
    const blocks = buffer.split("\n\n");
    buffer = blocks.pop() ?? "";

    for (const block of blocks) {
      if (terminated || signal?.aborted) {
        return;
      }
      await dispatchBlock(block);
    }
  };

  const onAbort = () => {
    void reader.cancel().catch(() => {
      // Ignore cancel errors when stream is already closed or errored
    });
  };

  if (signal) {
    signal.addEventListener("abort", onAbort, { once: true });
  }

  try {
    if (signal?.aborted) {
      return;
    }

    while (!terminated && !signal?.aborted) {
      let readResult: ReadableStreamReadResult<Uint8Array>;
      try {
        readResult = await reader.read();
      } catch (error) {
        if (signal?.aborted) {
          return;
        }
        throw error;
      }

      if (signal?.aborted) {
        return;
      }

      const { done, value } = readResult;
      if (done) {
        const flushed = decoder.decode();
        appendText(flushed, true);
        await drainCompleteBlocks();

        if (!terminated && !signal?.aborted && buffer.length > 0) {
          const trailing = buffer;
          buffer = "";
          await dispatchBlock(trailing);
        }

        if (!terminated && !signal?.aborted) {
          await onUnexpectedEof?.();
        }
        return;
      }

      if (value && value.byteLength > 0) {
        appendText(decoder.decode(value, { stream: true }), false);
        await drainCompleteBlocks();
      }
    }
  } finally {
    if (signal) {
      signal.removeEventListener("abort", onAbort);
    }
    try {
      await reader.cancel();
    } catch {
      // Reader or underlying stream may already be closed or errored
    }
    try {
      reader.releaseLock();
    } catch {
      // Lock may already be released
    }
  }
}
