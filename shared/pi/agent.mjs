// One process per request. No CLI, workspace discovery, inherited sessions or built-in tools.
import { createInterface } from 'node:readline';
import { Agent } from '@earendil-works/pi-agent-core';
import { streamSimple } from '@earendil-works/pi-ai/api/openai-completions';
import { streamSimple as anthropicStream } from '@earendil-works/pi-ai/api/anthropic-messages';
import { AssistantMessageEventStream } from '@earendil-works/pi-ai/utils/event-stream';

const lines = createInterface({ input: process.stdin, crlfDelay: Infinity });
const input = lines[Symbol.asyncIterator]();
const stdoutWrite = (value) => process.stdout.write(JSON.stringify(value) + '\n');
async function receiveOneShot() {
  const { value, done } = await input.next();
  if (done) throw new Error('Disconnected');
  return JSON.parse(value);
}

function endpoint(request) {
  if (request.provider === 'native') return '';
  const url = new URL(request.baseURL);
  if (!['http:', 'https:'].includes(url.protocol) || url.username || url.password || url.search || url.hash) throw new Error('Invalid endpoint');
  url.pathname = url.pathname.replace(/\/+$/, '').replace(/\/chat\/completions$/, '');
  if (request.provider === 'anthropic') url.pathname = url.pathname.replace(/\/v1(\/messages)?$/, '');
  if (request.provider === 'ollama' && !url.pathname.endsWith('/v1')) url.pathname = url.pathname.replace(/\/$/, '') + '/v1';
  return url.href.replace(/\/$/, '');
}

const usage = { input: 0, output: 0, cacheRead: 0, cacheWrite: 0, totalTokens: 0 };
const cost = { input: 0, output: 0, cacheRead: 0, cacheWrite: 0, total: 0 };
function extractHttpStatus(message) {
  if (typeof message !== 'string' || !message) return null;
  const explicit = message.match(/(?:HTTP(?:\/\d(?:\.\d)?)?|status(?:\s*code)?)\s*[:=]?\s*([45]\d\d)\b/i);
  if (explicit) return explicit[1];
  const leading = message.match(/^\s*([45]\d\d)(?:\s+|[.:]|$)/);
  if (leading && leading[1] !== '443') return leading[1];
  const bare = message.match(/(?<![:.\d])\b([45]\d\d)\b(?!\.\d)/);
  if (bare && bare[1] !== '443') return bare[1];
  return null;
}
function assistant(model, text) {
  return { role: 'assistant', api: model.api, provider: model.provider, model: model.id,
    content: [{ type: 'text', text }], usage: { ...usage, cost }, stopReason: 'stop', timestamp: Date.now() };
}

// Apple FoundationModels stays in the native host; it is a model adapter, not another agent loop.
function nativeStream(model, sendFn, receiveFn) {
  const stream = new AssistantMessageEventStream();
  const message = assistant(model, '');
  stream.push({ type: 'start', partial: message });
  sendFn({ type: 'native' });
  receiveFn().then(({ text }) => {
    if (!text) throw new Error('Empty answer');
    message.content[0].text = text;
    stream.push({ type: 'text_delta', contentIndex: 0, delta: text, partial: message });
    stream.push({ type: 'done', reason: 'stop', message });
    stream.end();
  }).catch(() => {
    stream.push({ type: 'error', reason: 'error', error: { ...message, stopReason: 'error' } });
    stream.end();
  });
  return stream;
}

async function run(request, sendFn, receiveFn) {
  const native = request.provider === 'native';
  const anthropic = request.provider === 'anthropic';
  if (!['openai', 'ollama', 'anthropic', 'native'].includes(request.provider)) throw new Error('Invalid provider');
  const baseUrl = endpoint(request);
  const openai = !native && new URL(baseUrl).hostname === 'api.openai.com';
  const model = {
    id: request.model, name: request.model, provider: 'tally', api: anthropic ? 'anthropic-messages' : 'openai-completions',
    baseUrl, input: ['text', 'image'], reasoning: false,
    contextWindow: 128000, maxTokens: request.maxTokens || 4096, cost,
    compat: anthropic ? {} : { supportsStore: false, supportsDeveloperRole: false, supportsUsageInStreaming: false,
      maxTokensField: openai ? 'max_completion_tokens' : 'max_tokens', supportsStrictMode: false },
  };
  let rounds = 0, calls = 0, emitted = false;
  const tools = (native ? [] : request.tools ?? []).map(({ name, description, parameters }) => ({
    name, label: name, description, parameters,
    async execute(id, args) {
      if (++calls > 8) throw new Error('Tool budget exhausted');
      sendFn({ type: 'tool', id, name, args });
      const result = await receiveFn();
      if (result.id !== id || result.error) throw new Error('Lookup failed');
      return { content: [{ type: 'text', text: result.text.slice(0, 12000) }] };
    },
  }));
  const messages = (request.history ?? []).map(({ role, text }) => role === 'assistant' ? assistant(model, text)
    : { role: 'user', content: text, timestamp: Date.now() });
  const agent = new Agent({
    initialState: { systemPrompt: request.system, model, messages, tools },
    toolExecution: 'sequential', identity: { attribution: null },
    getApiKey: () => request.provider === 'ollama' ? 'ollama' : request.apiKey,
    streamFn: (model, context, options) => {
      if (++rounds > 4) throw new Error('Turn budget exhausted');
      if (native) return nativeStream(model, sendFn, receiveFn);
      const stream = anthropic ? anthropicStream : streamSimple;
      return stream(model, context, {
        ...options, maxTokens: model.maxTokens, maxRetries: 0, cacheRetention: 'none',
        fetch: (input, init) => fetch(input, { ...init, redirect: 'error' }),
        onPayload: payload => {
          if (openai && request.fast && /^(o[134]|gpt-5)/.test(model.id)) payload.reasoning_effort = 'low';
        },
      });
    },
  });
  agent.subscribe(event => {
    if (event.type === 'message_update' && event.assistantMessageEvent.type === 'text_delta') {
      emitted = true;
      sendFn({ type: 'delta', text: event.assistantMessageEvent.delta });
    }
  });
  const images = (request.images ?? []).map(data => ({ type: 'image', mimeType: 'image/jpeg', data }));
  await agent.prompt(request.prompt, images);
  const last = agent.state.messages.at(-1);
  if (last?.role !== 'assistant' || !['stop','length'].includes(last.stopReason)) {
    const errMsg = last?.errorMessage ?? '';
    const code = extractHttpStatus(errMsg);
    // Text-only compatible endpoints often reject images before the first token.
    // Never replay a tool invocation, or send the request to a different model.
    if (!calls && !emitted && images.length && ['400','422'].includes(code)) {
      return run({ ...request, images: [] }, sendFn, receiveFn);
    }
    if (code) {
      sendFn({ type: 'error', text: `Pi · HTTP ${code}` });
    } else if (/ECONNREFUSED|ENOTFOUND|ETIMEDOUT|ECONNRESET|fetch failed|network|socket|timeout/i.test(errMsg)) {
      sendFn({ type: 'error', text: 'Pi 网络连接失败，请检查接口地址、网络或服务状态。' });
    } else {
      sendFn({ type: 'error', text: 'Pi 请求失败，请检查模型、接口和工具权限。' });
    }
  } else sendFn({ type: 'done', rounds, calls });
}

async function runDaemon() {
  const IDLE_MS = 5 * 60 * 1000;
  let idleTimer = null;
  const resetIdle = () => {
    if (idleTimer) clearTimeout(idleTimer);
    idleTimer = setTimeout(() => {
      lines.close();
      process.exit(0);
    }, IDLE_MS);
    idleTimer.unref?.();
  };

  try {
    while (true) {
      resetIdle();
      const { value, done } = await input.next();
      if (idleTimer) { clearTimeout(idleTimer); idleTimer = null; }
      if (done) break;
      let msg;
      try { msg = JSON.parse(value); } catch { continue; }
      if (msg.type === 'shutdown') break;
      if (msg.type !== 'request' || !msg.reqId || !msg.payload) continue;

      const reqId = msg.reqId;
      const sendForReq = (ev) => stdoutWrite({ reqId, ...ev });
      const receiveForReq = async () => {
        while (true) {
          const { value: v, done: d } = await input.next();
          if (d) throw new Error('Disconnected');
          const parsed = JSON.parse(v);
          if (parsed.type === 'shutdown') throw new Error('Shutdown');
          // A native/tool reply may arrive after its turn was cancelled.
          if (parsed.reqId !== reqId && ['response', 'cancel'].includes(parsed.type)) continue;
          if (parsed.reqId !== reqId || parsed.type !== 'response') throw new Error('Protocol mismatch');
          return parsed.payload ?? {};
        }
      };

      const deadline = setTimeout(() => {
        sendForReq({ type: 'error', text: 'Pi 请求超时。' });
        process.exit(1);
      }, 120000);
      try {
        await run(msg.payload, sendForReq, receiveForReq);
      } catch {
        sendForReq({ type: 'error', text: 'Pi 未能完成本次请求。' });
      } finally {
        clearTimeout(deadline);
      }
    }
  } finally {
    if (idleTimer) clearTimeout(idleTimer);
    lines.close();
    process.stdin.pause();
  }
}

if (process.argv.includes('--daemon')) {
  runDaemon();
} else {
  const deadline = setTimeout(() => process.exit(1), 120000);
  receiveOneShot()
    .then(req => run(req, stdoutWrite, receiveOneShot))
    .catch(() => stdoutWrite({ type: 'error', text: 'Pi 未能完成本次请求。' }))
    .finally(() => {
      clearTimeout(deadline);
      lines.close();
      process.stdin.pause();
    });
}
