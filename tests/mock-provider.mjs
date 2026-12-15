// Deterministic OpenAI-compatible mock provider for the OmniRoute smoke test.
//
// Serves just enough of the OpenAI contract for OmniRoute's self-hosted entry
// (OMNIROUTE_SELF_HOSTED_PROVIDERS_FILE) to exercise routing, non-streaming and
// streaming without any real provider key.
import { createServer } from "node:http";

const port = Number(process.env.MOCK_PORT || 21020);

/** Send a JSON response. */
function json(res, code, body) {
  const payload = JSON.stringify(body);
  res.writeHead(code, {
    "content-type": "application/json",
    "content-length": Buffer.byteLength(payload),
  });
  res.end(payload);
}

const server = createServer((req, res) => {
  let raw = "";
  req.on("data", (chunk) => (raw += chunk));
  req.on("end", () => {
    const url = new URL(req.url, `http://127.0.0.1:${port}`);

    if (req.method === "GET" && url.pathname === "/v1/models") {
      return json(res, 200, {
        object: "list",
        data: [{ id: "mock-model", object: "model", owned_by: "mock" }],
      });
    }

    if (req.method === "POST" && url.pathname === "/v1/chat/completions") {
      let body = {};
      try {
        body = JSON.parse(raw || "{}");
      } catch {}
      const model = body.model || "mock-model";

      if (body.stream) {
        res.writeHead(200, { "content-type": "text/event-stream", "cache-control": "no-cache" });
        const base = { id: "cmpl-mock", object: "chat.completion.chunk", created: 1, model };
        res.write(
          `data: ${JSON.stringify({
            ...base,
            choices: [{ index: 0, delta: { role: "assistant", content: "MOCK_STREAM_OK" }, finish_reason: null }],
          })}\n\n`
        );
        res.write(
          `data: ${JSON.stringify({
            ...base,
            choices: [{ index: 0, delta: {}, finish_reason: "stop" }],
          })}\n\n`
        );
        res.write("data: [DONE]\n\n");
        return res.end();
      }

      return json(res, 200, {
        id: "cmpl-mock",
        object: "chat.completion",
        created: 1,
        model,
        choices: [
          { index: 0, message: { role: "assistant", content: "MOCK_OK" }, finish_reason: "stop" },
        ],
        usage: { prompt_tokens: 3, completion_tokens: 2, total_tokens: 5 },
      });
    }

    json(res, 404, { error: { message: `mock: no route ${req.method} ${url.pathname}` } });
  });
});

server.listen(port, "127.0.0.1", () => console.log(`mock provider listening on 127.0.0.1:${port}`));
