// 99Food sandbox webhook registration endpoint. Fail closed until the provider's
// callback signature, event schema and acknowledgement contract are verified.
const json = (body: unknown, status: number, headers: Record<string,string> = {}) =>
  new Response(JSON.stringify(body), {status, headers: {
    "content-type": "application/json; charset=utf-8",
    "cache-control": "no-store",
    "x-content-type-options": "nosniff",
    ...headers
  }});
Deno.serve((request: Request) => {
  if (request.method === "GET" || request.method === "HEAD") {
    const status = json({service:"pitacco-99food-webhook", environment:"sandbox", endpoint:"available", event_ingestion:"disabled_pending_provider_authentication"}, 200);
    return request.method === "HEAD" ? new Response(null,{status:200,headers:status.headers}) : status;
  }
  if (request.method !== "POST") return json({error:"method_not_allowed"},405,{"allow":"GET, HEAD, POST"});
  // Never acknowledge, persist, log or process unverified customer/order data.
  // The portal can register this stable URL while app credentials are issued.
  return json({error:"webhook_ingestion_not_configured"},503,{"retry-after":"300"});
});
