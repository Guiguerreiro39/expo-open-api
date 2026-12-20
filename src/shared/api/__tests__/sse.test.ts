import { describe, expect, it } from "vitest";
import { consumeSseStream, parseSseBlock, type SseEvent } from "@/shared/api/sse";

const encoder = new TextEncoder();

function createChunkedStream(
  chunks: ReadonlyArray<string | Uint8Array>,
): ReadableStream<Uint8Array> {
  return new ReadableStream<Uint8Array>({
    start(controller) {
      for (const chunk of chunks) {
        controller.enqueue(typeof chunk === "string" ? encoder.encode(chunk) : chunk);
      }
      controller.close();
    },
  });
}

function createControlledStream() {
  let controllerRef: ReadableStreamDefaultController<Uint8Array> | null = null;
  let cancelled = false;

  const stream = new ReadableStream<Uint8Array>({
    start(controller) {
      controllerRef = controller;
    },
    cancel() {
      cancelled = true;
    },
  });

  return {
    stream,
    isCancelled: () => cancelled,
    enqueue(chunk: string | Uint8Array) {
      controllerRef?.enqueue(typeof chunk === "string" ? encoder.encode(chunk) : chunk);
    },
    close() {
      controllerRef?.close();
    },
    error(err: unknown) {
      controllerRef?.error(err);
    },
  };
}

describe("parseSseBlock", () => {
  it("parses event, data, id, and retry fields and strips at most one leading space", () => {
    const block = [
      "event: token",
      "id: evt-42",
      "retry: 3000",
      "data:  leading-space-preserved ",
    ].join("\n");

    expect(parseSseBlock(block)).toEqual({
      event: "token",
      id: "evt-42",
      retry: 3000,
      data: " leading-space-preserved ",
    });
  });

  it("defaults event to 'message' and joins multi-line data fields with '\\n'", () => {
    const block = ["data: line one", "data:line two", "data:", "data"].join("\n");

    expect(parseSseBlock(block)).toEqual({
      event: "message",
      data: "line one\nline two\n\n",
    });
  });

  it("ignores comment lines and empty lines alongside data fields", () => {
    const block = [": keepalive", "", "event: delta", ": mid-block comment", "data: hello"].join(
      "\n",
    );

    expect(parseSseBlock(block)).toEqual({
      event: "delta",
      data: "hello",
    });
  });

  it("returns null for empty, comment-only, or data-less blocks", () => {
    expect(parseSseBlock("")).toBeNull();
    expect(parseSseBlock("\n\n")).toBeNull();
    expect(parseSseBlock(": keepalive\n: heartbeat")).toBeNull();
    expect(parseSseBlock("event: ping\nid: 1\nretry: 1000")).toBeNull();
  });

  it("ignores invalid retry values and id values containing NUL", () => {
    const block = ["id: bad\0id", "retry: 12ms", "data: ok"].join("\n");

    expect(parseSseBlock(block)).toEqual({
      event: "message",
      data: "ok",
    });
  });

  it("resets event name to 'message' when an empty event field follows a named event and handles CRLF", () => {
    const block = "event: custom\r\nevent:\r\ndata: fallback";

    expect(parseSseBlock(block)).toEqual({
      event: "message",
      data: "fallback",
    });
  });
});

describe("consumeSseStream", () => {
  it("handles split CRLF separators across chunk boundaries (\\r | \\n\\r\\n and \\r\\n\\r | \\n)", async () => {
    const events: SseEvent[] = [];
    let unexpectedEofCalls = 0;

    const stream = createChunkedStream([
      "event: delta\r\ndata: first\r",
      "\n\r\nevent: delta\r\ndata: second\r\n\r",
      "\nevent: done\r\ndata: [DONE]\r\n\r\n",
    ]);

    await consumeSseStream(stream.getReader(), {
      onEvent: (event) => {
        events.push(event);
      },
      onUnexpectedEof: () => {
        unexpectedEofCalls += 1;
      },
    });

    expect(events).toEqual([
      { event: "delta", data: "first" },
      { event: "delta", data: "second" },
      { event: "done", data: "[DONE]" },
    ]);
    expect(unexpectedEofCalls).toBe(0);
  });

  it("handles single-byte chunks and empty chunks across CRLF event streams", async () => {
    const payload = [
      ": keepalive",
      "",
      "event: token",
      "id: 1",
      "retry: 1500",
      "data: hello",
      "data:  world",
      "",
      "event: done",
      "data: ok",
      "",
      "",
    ].join("\r\n");

    const rawBytes = encoder.encode(payload);
    const chunks: Uint8Array[] = [];
    for (let i = 0; i < rawBytes.length; i += 1) {
      chunks.push(rawBytes.slice(i, i + 1));
      if (i % 5 === 0) {
        chunks.push(new Uint8Array(0));
      }
    }

    const events: SseEvent[] = [];
    let unexpectedEofCalls = 0;

    await consumeSseStream(createChunkedStream(chunks).getReader(), {
      onEvent: (event) => {
        events.push(event);
      },
      onUnexpectedEof: () => {
        unexpectedEofCalls += 1;
      },
    });

    expect(events).toEqual([
      { event: "token", id: "1", retry: 1500, data: "hello\n world" },
      { event: "done", data: "ok" },
    ]);
    expect(unexpectedEofCalls).toBe(0);
  });

  it("decodes multi-byte UTF-8 characters split across chunk boundaries", async () => {
    const fullBytes = encoder.encode(
      "event: token\ndata: Café 🚀 日本語\n\nevent: done\ndata: fin\n\n",
    );
    // Split every 2 bytes so 3-byte and 4-byte UTF-8 sequences are cut mid-codepoint
    const chunks: Uint8Array[] = [];
    for (let i = 0; i < fullBytes.length; i += 2) {
      chunks.push(fullBytes.slice(i, i + 2));
    }

    const events: SseEvent[] = [];
    await consumeSseStream(createChunkedStream(chunks).getReader(), {
      onEvent: (event) => {
        events.push(event);
      },
    });

    expect(events).toEqual([
      { event: "token", data: "Café 🚀 日本語" },
      { event: "done", data: "fin" },
    ]);
  });

  it("handles lone CR line endings across chunks and at EOF", async () => {
    const events: SseEvent[] = [];
    const stream = createChunkedStream(["data: one\r", "\revent: done\rdata: two\r"]);

    let unexpectedEofCalls = 0;
    await consumeSseStream(stream.getReader(), {
      onEvent: (event) => {
        events.push(event);
      },
      onUnexpectedEof: () => {
        unexpectedEofCalls += 1;
      },
    });

    expect(events).toEqual([
      { event: "message", data: "one" },
      { event: "done", data: "two" },
    ]);
    expect(unexpectedEofCalls).toBe(0);
  });

  it("supports custom isTerminalEvent and stops reading without waiting for stream close", async () => {
    const controlled = createControlledStream();
    const events: SseEvent[] = [];
    let unexpectedEofCalls = 0;

    controlled.enqueue(
      "event: delta\ndata: a\n\nevent: finished\ndata: b\n\nevent: after\ndata: c\n\n",
    );

    await consumeSseStream(controlled.stream.getReader(), {
      isTerminalEvent: (event) => event.event === "finished",
      onEvent: async (event) => {
        await Promise.resolve();
        events.push(event);
      },
      onUnexpectedEof: () => {
        unexpectedEofCalls += 1;
      },
    });

    expect(events).toEqual([
      { event: "delta", data: "a" },
      { event: "finished", data: "b" },
    ]);
    expect(unexpectedEofCalls).toBe(0);
    expect(controlled.isCancelled()).toBe(true);
  });

  it("invokes onUnexpectedEof exactly once when stream ends without terminal event, including trailing buffered events", async () => {
    const events: SseEvent[] = [];
    const callOrder: string[] = [];

    const stream = createChunkedStream([
      "event: delta\ndata: first\n\n",
      "event: delta\ndata: trailing-without-double-newline",
    ]);

    await consumeSseStream(stream.getReader(), {
      onEvent: async (event) => {
        await Promise.resolve();
        events.push(event);
        callOrder.push(`event:${event.data}`);
      },
      onUnexpectedEof: async () => {
        await Promise.resolve();
        callOrder.push("unexpected-eof");
      },
    });

    expect(events).toEqual([
      { event: "delta", data: "first" },
      { event: "delta", data: "trailing-without-double-newline" },
    ]);
    expect(callOrder).toEqual([
      "event:first",
      "event:trailing-without-double-newline",
      "unexpected-eof",
    ]);
  });

  it("suppresses onUnexpectedEof and exits cleanly when signal is already aborted", async () => {
    const controlled = createControlledStream();
    controlled.enqueue("event: delta\ndata: should-not-run\n\n");

    const abortController = new AbortController();
    abortController.abort();

    const events: SseEvent[] = [];
    let unexpectedEofCalls = 0;

    await consumeSseStream(controlled.stream.getReader(), {
      signal: abortController.signal,
      onEvent: (event) => {
        events.push(event);
      },
      onUnexpectedEof: () => {
        unexpectedEofCalls += 1;
      },
    });

    expect(events).toEqual([]);
    expect(unexpectedEofCalls).toBe(0);
    expect(controlled.isCancelled()).toBe(true);
  });

  it("suppresses onUnexpectedEof and exits cleanly when aborted mid-stream while awaiting next chunk", async () => {
    const controlled = createControlledStream();
    const abortController = new AbortController();
    const events: SseEvent[] = [];
    let unexpectedEofCalls = 0;

    const consumePromise = consumeSseStream(controlled.stream.getReader(), {
      signal: abortController.signal,
      onEvent: (event) => {
        events.push(event);
      },
      onUnexpectedEof: () => {
        unexpectedEofCalls += 1;
      },
    });

    controlled.enqueue("event: delta\ndata: partial\n\n");
    await Promise.resolve();
    await Promise.resolve();

    abortController.abort();
    await consumePromise;

    expect(events).toEqual([{ event: "delta", data: "partial" }]);
    expect(unexpectedEofCalls).toBe(0);
    expect(controlled.isCancelled()).toBe(true);
  });

  it("suppresses onUnexpectedEof and returns cleanly when reader.read() rejects after abort", async () => {
    const controlled = createControlledStream();
    const abortController = new AbortController();
    let unexpectedEofCalls = 0;

    const consumePromise = consumeSseStream(controlled.stream.getReader(), {
      signal: abortController.signal,
      onEvent: () => {},
      onUnexpectedEof: () => {
        unexpectedEofCalls += 1;
      },
    });

    // Simulate fetch aborting and erroring the underlying stream with AbortError
    const abortErr = new DOMException("The operation was aborted.", "AbortError");
    controlled.error(abortErr);
    abortController.abort();

    await expect(consumePromise).resolves.toBeUndefined();
    expect(unexpectedEofCalls).toBe(0);
  });

  it("rethrows stream errors when signal is not aborted", async () => {
    const controlled = createControlledStream();
    let unexpectedEofCalls = 0;

    const consumePromise = consumeSseStream(controlled.stream.getReader(), {
      onEvent: () => {},
      onUnexpectedEof: () => {
        unexpectedEofCalls += 1;
      },
    });

    controlled.error(new Error("Socket reset"));

    await expect(consumePromise).rejects.toThrow("Socket reset");
    expect(unexpectedEofCalls).toBe(0);
  });

  it("treats a trailing buffered terminal event at EOF as clean completion without onUnexpectedEof", async () => {
    const events: SseEvent[] = [];
    let unexpectedEofCalls = 0;

    const stream = createChunkedStream(["event: done\ndata: final"]);

    await consumeSseStream(stream.getReader(), {
      onEvent: (event) => {
        events.push(event);
      },
      onUnexpectedEof: () => {
        unexpectedEofCalls += 1;
      },
    });

    expect(events).toEqual([{ event: "done", data: "final" }]);
    expect(unexpectedEofCalls).toBe(0);
  });

  it("invokes onUnexpectedEof once on an empty stream", async () => {
    let unexpectedEofCalls = 0;

    await consumeSseStream(createChunkedStream([]).getReader(), {
      onEvent: () => {},
      onUnexpectedEof: () => {
        unexpectedEofCalls += 1;
      },
    });

    expect(unexpectedEofCalls).toBe(1);
  });

  it("stops dispatching remaining buffered events and suppresses onUnexpectedEof when aborted inside onEvent", async () => {
    const abortController = new AbortController();
    const events: SseEvent[] = [];
    let unexpectedEofCalls = 0;

    const stream = createChunkedStream(["event: delta\ndata: one\n\nevent: delta\ndata: two\n\n"]);

    await consumeSseStream(stream.getReader(), {
      signal: abortController.signal,
      onEvent: async (event) => {
        events.push(event);
        abortController.abort();
        await Promise.resolve();
      },
      onUnexpectedEof: () => {
        unexpectedEofCalls += 1;
      },
    });

    expect(events).toEqual([{ event: "delta", data: "one" }]);
    expect(unexpectedEofCalls).toBe(0);
  });

  it("ignores non-safe-integer retry values in parseSseBlock", () => {
    expect(parseSseBlock("retry: 10000000000000000000000000\ndata: ok")).toEqual({
      event: "message",
      data: "ok",
    });
  });

  it("propagates errors thrown by onEvent or onUnexpectedEof even when signal is aborted", async () => {
    const onEventAbort = new AbortController();
    await expect(
      consumeSseStream(createChunkedStream(["data: hello\n\n"]).getReader(), {
        signal: onEventAbort.signal,
        onEvent: () => {
          onEventAbort.abort();
          throw new Error("callback failure");
        },
      }),
    ).rejects.toThrow("callback failure");

    const onEofAbort = new AbortController();
    await expect(
      consumeSseStream(createChunkedStream(["data: partial\n\n"]).getReader(), {
        signal: onEofAbort.signal,
        onEvent: () => {},
        onUnexpectedEof: () => {
          onEofAbort.abort();
          throw new Error("eof failure");
        },
      }),
    ).rejects.toThrow("eof failure");
  });
});
