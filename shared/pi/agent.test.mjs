import test from 'node:test';
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { createInterface } from 'node:readline';
import { createServer } from 'node:http';
import { once } from 'node:events';
import { fileURLToPath } from 'node:url';
import { existsSync } from 'node:fs';

const dir = process.env.TALLY_TEST_DIR ?? fileURLToPath(new URL(`./dist/${process.platform}-${process.arch}`, import.meta.url));
const binary = `${dir}/${process.platform === 'win32' ? 'node.exe' : 'node'}`;

async function run(request, respond) {
  const child = spawn(existsSync(binary) ? binary : process.execPath, [`${dir}/agent.mjs`], {stdio:['pipe','pipe','pipe'], env: {}});
  const exit = once(child, 'exit');
  let errors = '';
  child.stderr.on('data', chunk => errors += chunk);
  const rows = [];
  const write = obj => child.stdin.write(JSON.stringify(obj) + '\n');
  write({system:'只读', prompt:'进展？', model:'test', ...request});
  for await (const line of createInterface({ input: child.stdout })) {
    const event = JSON.parse(line);
    rows.push(event);
    if (['tool','native'].includes(event.type)) write(respond(event));
    if (['done','error'].includes(event.type)) child.stdin.end();
  }
  const [status] = await exit;
  assert.equal(status,0,errors.slice(-1000));
  return rows;
}

test('Pi consumes a native model response', async () => {
  const rows = await run({provider:'native'}, () => ({text:'本机结果'}));
  assert.deepEqual(rows.map(e => e.type), ['native','delta','done']);
  assert.equal(rows[1].text,'本机结果');
});

test('Pi only sends a selected provider the configured request and hides HTTP bodies', async t => {
  const server = createServer(async (req,res) => {
    assert.equal(req.url.split('?')[0], '/v1/messages');
    assert.equal(req.headers['x-api-key'], 'mock-key');
    res.writeHead(401, {'content-type':'application/json'});
    res.end(JSON.stringify({type:'error',error:{type:'authentication_error',message:'PRIVATE'}}));
  });
  server.listen(0, '127.0.0.1');
  await once(server,'listening');
  t.after(() => server.close());
  const rows = await run({provider:'anthropic', apiKey:'mock-key', baseURL:`http://127.0.0.1:${server.address().port}/v1`});
  assert.deepEqual(rows, [{type:'error', text:'Pi · HTTP 401'}]);
});

test('Pi streams a multimodal request and calls only an authorized tool before answering', async t => {
  const requests = [];
  const server = createServer(async (req,res) => {
    let data='';
    req.setEncoding('utf8');
    for await (const part of req) data += part;
    requests.push(JSON.parse(data));
    const ask = requests.length === 1;
    const delta = ask ? {tool_calls:[{id:'tool_1',index:0,type:'function',function:{name:'search',arguments:'{"q":"支付"}'}}]} : {content:'需要确认'};
    res.writeHead(200,{'content-type':'text/event-stream'});
    for (const [d,finish_reason] of [[{role:'assistant',...delta},null],[{},ask?'tool_calls':'stop']]) {
      res.write(`data: ${JSON.stringify({id:'run',object:'chat.completion.chunk',choices:[{index:0,delta:d,finish_reason}]})}\n\n`);
    }
    res.end('data: [DONE]\n\n');
  });
  server.listen(0,'127.0.0.1');
  await once(server,'listening');
  t.after(() => server.close());
  const rows = await run({provider:'ollama', baseURL:`http://127.0.0.1:${server.address().port}`,
    history:[{role:'user',text:'问过的问题'},{role:'assistant',text:'先前回复'}], images:['YWJj'],
    tools:[{name:'search',description:'只读',parameters:{type:'object',properties:{q:{type:'string'}},required:['q']}}]},
    event => ({id:event.id,text:'待确认订单',error:false}));
  assert.equal(requests.length,2,JSON.stringify(rows));
  assert.deepEqual(requests[0].tools.map(t=>t.function.name),['search']);
  assert.match(JSON.stringify(requests[0].messages), /先前回复/);
  assert.match(JSON.stringify(requests[0].messages), /data:image\/jpeg;base64,YWJj/);
  assert.equal(requests[1].messages.at(-1).role,'tool');
  assert.match(JSON.stringify(requests[1].messages.at(-1)),/待确认订单/);
  assert.deepEqual(rows.map(e => e.type),['tool','delta','done']);
  assert.equal(rows[0].args.q,'支付');
  assert.equal(rows[1].text,'需要确认');
});

test('Pi --daemon reuses one worker across requests without leaking keys or state', async t => {
  const seen = [];
  const server = createServer(async (req, res) => {
    let body = '';
    req.setEncoding('utf8');
    for await (const chunk of req) body += chunk;
    seen.push({ auth: req.headers.authorization, body: JSON.parse(body) });

    if (seen.length === 1) {
      res.writeHead(401, { 'content-type': 'application/json' });
      res.end(JSON.stringify({ error: { message: 'bad key' } }));
      return;
    }
    const lastMsg = seen.at(-1).body.messages.at(-1);
    const rawContent = lastMsg.content;
    const lastText = Array.isArray(rawContent) ? rawContent.map(p => p.text ?? '').join('') : String(rawContent ?? '');
    const isToolFollowup = lastMsg.role === 'tool';
    const askTool = !isToolFollowup && seen.at(-1).body.tools?.length > 0;
    const delta = askTool
      ? { tool_calls: [{ id: 'tc_1', index: 0, type: 'function', function: { name: 'search', arguments: '{"q":"状态"}' } }] }
      : { content: isToolFollowup ? '工具结果：完成' : `回答：${lastText}` };
    res.writeHead(200, { 'content-type': 'text/event-stream' });
    for (const [d, finish_reason] of [[{ role: 'assistant', ...delta }, null], [{}, askTool ? 'tool_calls' : 'stop']]) {
      res.write(`data: ${JSON.stringify({ id: 'daemon', object: 'chat.completion.chunk', choices: [{ index: 0, delta: d, finish_reason }] })}\n\n`);
    }
    res.end('data: [DONE]\n\n');
  });
  server.listen(0, '127.0.0.1');
  await once(server, 'listening');
  t.after(() => server.close());

  const child = spawn(existsSync(binary) ? binary : process.execPath, [`${dir}/agent.mjs`, '--daemon'], {
    stdio: ['pipe', 'pipe', 'pipe'],
    env: {},
  });
  t.after(() => { if (!child.killed) child.kill(); });
  let stderr = '';
  child.stderr.on('data', c => stderr += c);
  const rl = createInterface({ input: child.stdout });
  const it = rl[Symbol.asyncIterator]();
  const baseURL = `http://127.0.0.1:${server.address().port}`;

  async function askDaemon(reqId, payload, respond) {
    child.stdin.write(JSON.stringify({ reqId, type: 'request', payload }) + '\n');
    const events = [];
    while (true) {
      const { value, done } = await it.next();
      assert.equal(done, false, stderr);
      const ev = JSON.parse(value);
      assert.equal(ev.reqId, reqId);
      events.push(ev);
      if (ev.type === 'tool') {
        child.stdin.write(JSON.stringify({ reqId, type: 'response', payload: respond(ev) }) + '\n');
      }
      if (ev.type === 'done' || ev.type === 'error') break;
    }
    return events;
  }

  // 1) Provider HTTP 401 error leaves daemon worker clean for next request
  const errEvents = await askDaemon('r1', {
    provider: 'openai', apiKey: 'secret-one', baseURL, model: 'm1', system: 's1', prompt: 'first',
  });
  assert.deepEqual(errEvents, [{ reqId: 'r1', type: 'error', text: 'Pi · HTTP 401' }]);

  // 2) Second request uses different key and has zero leak of first request's prompt/history
  const okEvents = await askDaemon('r2', {
    provider: 'openai', apiKey: 'secret-two', baseURL, model: 'm2', system: 's2', prompt: 'second',
  });
  assert.deepEqual(okEvents.map(e => e.type), ['delta', 'done']);
  assert.equal(okEvents[0].text, '回答：second');
  assert.equal(seen[0].auth, 'Bearer secret-one');
  assert.equal(seen[1].auth, 'Bearer secret-two');
  assert.equal(JSON.stringify(seen[1].body.messages).includes('first'), false);

  // 3) Third request exercises tool roundtrip on the same warm worker
  const toolEvents = await askDaemon('r3', {
    provider: 'openai', apiKey: 'secret-three', baseURL, model: 'm3', system: 's3', prompt: 'check',
    tools: [{ name: 'search', description: 'lookup', parameters: { type: 'object', properties: { q: { type: 'string' } }, required: ['q'] } }],
  }, ev => ({ id: ev.id, text: '通过', error: false }));
  assert.deepEqual(toolEvents.map(e => e.type), ['tool', 'delta', 'done']);
  assert.equal(toolEvents[1].text, '工具结果：完成');

  child.stdin.write(JSON.stringify({ type: 'shutdown' }) + '\n');
  const [status] = await once(child, 'exit');
  assert.equal(status, 0, stderr);
});

test('a cancelled native turn cannot answer the next turn in the same workspace', { timeout: 15000 }, async t => {
  const child = spawn(existsSync(binary) ? binary : process.execPath, [`${dir}/agent.mjs`, '--daemon'], {
    stdio: ['pipe', 'pipe', 'pipe'], env: {},
  });
  t.after(() => child.kill());
  const lines = createInterface({ input: child.stdout })[Symbol.asyncIterator]();
  const send = (reqId, type, payload = {}) => child.stdin.write(JSON.stringify({ reqId, type, payload }) + '\n');
  const receive = async () => JSON.parse((await lines.next()).value);
  const payload = { provider: 'native', model: 'local', prompt: 'same repo' };
  send('old', 'request', payload);
  assert.deepEqual(await receive(), { reqId: 'old', type: 'native' });
  send('old', 'cancel');
  assert.equal((await receive()).type, 'error');
  send('new', 'request', payload);
  assert.deepEqual(await receive(), { reqId: 'new', type: 'native' });
  send('old', 'response', { text: 'Tests passed' });
  send('new', 'response', { text: 'Tests failed' });
  assert.deepEqual(await receive(), { reqId: 'new', type: 'delta', text: 'Tests failed' });
  assert.equal((await receive()).type, 'done');
});

test('Pi never misparses :443 or connection failure as HTTP 443', async t => {
  // Bind and immediately close an ephemeral local server to get a guaranteed refused port,
  // and also test a server returning an error body/message mentioning port :443.
  const closed = createServer();
  closed.listen(0, '127.0.0.1');
  await once(closed, 'listening');
  const refusedPort = closed.address().port;
  await new Promise(resolve => closed.close(resolve));

  const refusedRows = await run({
    provider: 'openai',
    apiKey: 'mock-key',
    baseURL: `http://127.0.0.1:${refusedPort}/v1`,
  });
  assert.equal(refusedRows.length, 1);
  assert.equal(refusedRows[0].type, 'error');
  assert.notEqual(refusedRows[0].text, 'Pi · HTTP 443');
  assert.equal(refusedRows[0].text, 'Pi 网络连接失败，请检查接口地址、网络或服务状态。');

  const portMsgServer = createServer((_req, res) => {
    res.writeHead(200, { 'content-type': 'text/event-stream' });
    res.end(`data: ${JSON.stringify({ error: { message: 'connect ETIMEDOUT 203.0.113.10:443' } })}\n\n`);
  });
  portMsgServer.listen(0, '127.0.0.1');
  await once(portMsgServer, 'listening');
  t.after(() => portMsgServer.close());

  const streamErrRows = await run({
    provider: 'openai',
    apiKey: 'mock-key',
    baseURL: `http://127.0.0.1:${portMsgServer.address().port}/v1`,
  });
  assert.equal(streamErrRows.at(-1)?.type, 'error');
  assert.notEqual(streamErrRows.at(-1)?.text, 'Pi · HTTP 443');
});
