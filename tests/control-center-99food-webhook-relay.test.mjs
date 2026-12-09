import assert from 'node:assert/strict';
import {test} from 'node:test';
import {handleIntegrationBootstrap} from '../cloudflare/integration-bootstrap.mjs';

const sandbox = 'https://pitacco.com.br/api/integrations/webhooks/99food/sandbox';
const key = 'a'.repeat(43);
const env = {PITACCO_99FOOD_SANDBOX_RELAY_KEY: key};
const signature = 'b'.repeat(32);
const payload = '{ "order_id": "fixture\\u002d1" }\n';
const post = (url = sandbox, headers = {}, body = payload) => new Request(url, {
 method: 'POST',
 headers: {'didi-header-sign': signature, 'content-type': 'application/json', ...headers},
 body,
});

const noUpstream = () => assert.fail('The request must never reach the receiver');

test('99Food production stays blocked even with a configured sandbox relay', async () => {
 const url = sandbox.replace('/sandbox', '/production');
 let calls = 0;
 const fetcher = () => { calls++; };
 const status = await handleIntegrationBootstrap(new Request(url), env, fetcher);
 assert.equal((await status.json()).accepts_events, false);
 assert.equal((await handleIntegrationBootstrap(post(url), env, fetcher)).status, 503);
 assert.equal(calls, 0);
});

test('99Food rejects malformed signatures, encoded payloads and oversized bodies at the relay', async () => {
 assert.equal((await handleIntegrationBootstrap(post(sandbox, {'didi-header-sign': ''}), env, noUpstream)).status, 401);
 assert.equal((await handleIntegrationBootstrap(post(sandbox, {'content-encoding': 'gzip'}), env, noUpstream)).status, 415);
 assert.equal((await handleIntegrationBootstrap(post(sandbox, {}, 'x'.repeat(1048577)), env, noUpstream)).status, 413);
});

test('99Food forwards original bytes and acknowledges only the dedicated receiver success', async () => {
 let calls = 0;
 const response = await handleIntegrationBootstrap(post(sandbox, {
  authorization: 'Bearer untrusted',
  'x-pitacco-99food-relay-key': 'untrusted',
 }), env, (url, options) => {
  calls++;
  assert.equal(url, 'https://api.pitacco.com.br/functions/v1/integration-99food-sandbox-webhook/sandbox');
  assert.deepEqual(options.body, new TextEncoder().encode(payload));
  assert.equal(options.headers['didi-header-sign'], signature);
  assert.equal(options.headers['x-pitacco-99food-relay-key'], key);
  assert.equal(options.headers.authorization, undefined);
  assert.equal(options.redirect, 'manual');
  return Response.json({errno: 0, errmsg: 'ok', internal: 'private'});
 });
 assert.equal(calls, 1);
 assert.equal(response.status, 200);
 assert.deepEqual(await response.json(), {errno: 0, errmsg: 'ok'});
});

test('99Food bootstrap does not acknowledge redirects, disabled receivers or unexpected receipts', async () => {
 for (const upstream of [
  Response.redirect('https://example.invalid/', 307),
  Response.json({errno: 1}, {status: 503}),
  Response.json({errno: '0', errmsg: 'ok'}),
 ]) {
  const response = await handleIntegrationBootstrap(post(), env, () => upstream);
  assert.equal(response.status, 503);
  assert.equal((await response.json()).errno, 1);
 }
 const status = await handleIntegrationBootstrap(new Request(sandbox), env, () => Response.json({
  protocol: 'pitacco-99food-receiver-v1', environment: 'sandbox', ready: false,
 }));
 assert.equal(status.status, 200);
 const receipt = await status.json();
 assert.equal(receipt.accepts_events, false);
 assert.equal(receipt.provider_verified, false);
});
