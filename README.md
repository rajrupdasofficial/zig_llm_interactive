# ⬡ Granite Chat — Zig WebSocket × IBM Granite 4.0 Micro

A lightweight, zero-dependency chat interface built in **Zig** that bridges a browser WebSocket client to a locally hosted **IBM Granite 4.0 Micro** LLM via `llama_cpp.server`. Tokens stream in real-time from the model directly into the chat UI.

---

![Granite Chat Demo](./docs/preview.png)

---

## 🗂 Project Structure

```
websock_zig/
├── src/
│   └── main.zig        # Zig WebSocket server + LLM HTTP bridge
├── client.html         # Browser chat UI
├── build.zig           # Zig build script
└── build.zig.zon       # Zig package manifest
```

---

## ⚙️ How It Works

```
Browser (client.html)
       │  WebSocket ws://127.0.0.1:9000
       ▼
  Zig WS Server (main.zig)
       │  HTTP POST /v1/chat/completions (SSE stream)
       ▼
  llama_cpp.server  →  granite-4.0-micro-Q4_K_S.gguf
       │  port 8000
```

1. The browser connects to the Zig server over WebSocket on port **9000**
2. When you send a message, the Zig server forwards it to `llama_cpp.server` on port **8000** via a raw HTTP POST
3. The LLM streams back tokens as **Server-Sent Events (SSE)**
4. Each token is JSON-encoded as `{"token":"..."}` and pushed over WebSocket to the browser in real time
5. When streaming ends, `{"done":true}` is sent to finalise the message bubble

---

## 🛠 Prerequisites

| Dependency | Install |
|---|---|
| **Zig** ≥ 0.13 | [ziglang.org/download](https://ziglang.org/download/) |
| **Python** ≥ 3.10 | System package manager |
| **llama-cpp-python** with server | `pip install llama-cpp-python[server]` |
| **Granite 4.0 Micro GGUF** | Download from HuggingFace |

---

## 🚀 Getting Started

### 1. Download the model

```bash
# Place the model file at:
./granite-4.0-micro-gguf/granite-4.0-micro-Q4_K_S.gguf
```

### 2. Start the LLM server

Open a terminal and run:

```bash
python -m llama_cpp.server \
  --model ./granite-4.0-micro-gguf/granite-4.0-micro-Q4_K_S.gguf \
  --port 8000
```

Wait until you see:
```
INFO:     Application startup complete.
INFO:     Uvicorn running on http://localhost:8000
```

### 3. Build the Zig WebSocket server

```bash
zig build -Doptimize=ReleaseFast
```

### 4. Run the Zig server

```bash
./zig-out/bin/zig-llm-ws
```

Expected output:
```
info: LLM  -> http://127.0.0.1:8000
info: WS   -> ws://127.0.0.1:9000
```

### 5. Open the chat UI

Open `client.html` directly in your browser:

```
file:///path/to/websock_zig/client.html
```

The status badge in the top-right should turn **green** and show **Connected**.

---

## 💬 Using the Chat Window

| Action | How |
|---|---|
| **Send a message** | Type in the input box and press **Enter** |
| **New line in input** | Press **Shift + Enter** |
| **Send via button** | Click the teal **Send** button |
| **Wait for response** | A blinking cursor appears while Granite is generating |
| **Auto-scroll** | Chat scrolls automatically as tokens stream in |
| **Reconnect** | If disconnected, the UI retries every 2 seconds automatically |

### Custom ports

If you need different ports:

```bash
# Usage: ./zig-llm-ws [llm_port] [ws_port]
./zig-out/bin/zig-llm-ws 8000 9000
```

Then update `WS_URL` in `client.html`:
```javascript
const WS_URL = 'ws://127.0.0.1:9000/';
```

---

## 🔧 Configuration

| Parameter | Default | Description |
|---|---|---|
| `llm_port` | `8000` | Port where `llama_cpp.server` is running |
| `ws_port` | `9000` | Port the Zig WebSocket server listens on |
| `max_tokens` | `2048` | Max tokens per response |
| `temperature` | `0.7` | Model creativity (0.0 = deterministic, 1.0 = creative) |

To change `max_tokens` or `temperature`, edit the JSON body in `callLlm()` inside `src/main.zig` and rebuild.

---

## 🧠 Model

**IBM Granite 4.0 Micro** is a compact, efficient language model optimised for instruction-following tasks. The `Q4_K_S` quantisation reduces memory usage while preserving response quality — suitable for running on consumer hardware without a GPU.

---

## 📄 License

BSD-3-Clause
