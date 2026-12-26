// Checks MCP and receipt photos end to end against a THROWAWAY instance (it registers a user).
// Usage: node smoke-test.mjs <base-url> <receipt.png> [expected-amount]
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import { basename } from "node:path";

const [base, receipt, expectedAmount = "23.90"] = process.argv.slice(2);
assert(base && receipt, "usage: node smoke-test.mjs <base-url> <receipt.png> [expected-amount]");

async function api(path, { token, body, form } = {}) {
  const res = await fetch(`${base}/api/${path}`, {
    method: "POST",
    headers: {
      "X-Timezone-Name": "Asia/Kuala_Lumpur",
      "X-Timezone-Offset": "480",
      ...(token && { Authorization: `Bearer ${token}` }),
      ...(body && { "Content-Type": "application/json" }),
    },
    body: form ?? JSON.stringify(body),
  });
  const json = await res.json();
  assert(json.success, `${path}: HTTP ${res.status} ${JSON.stringify(json)}`);
  return json.result;
}

let rpcId = 0;
async function mcp(token, method, params = {}) {
  const res = await fetch(`${base}/mcp`, {
    method: "POST",
    headers: { "Content-Type": "application/json", Authorization: `Bearer ${token}` },
    body: JSON.stringify({ jsonrpc: "2.0", id: ++rpcId, method, params }),
  });
  const json = await res.json();
  assert(json.result && !json.result.isError, `${method}: HTTP ${res.status} ${JSON.stringify(json)}`);
  return json.result;
}

const id = Date.now().toString(36);
const password = crypto.randomUUID();
const look = { icon: "1", color: "000000" };
const { token } = await api("register.json", {
  body: {
    username: `smoke${id}`, email: `smoke${id}@example.com`, nickname: "Smoke", password,
    language: "en", defaultCurrency: "MYR", firstDayOfWeek: 1,
    categories: [{ name: "Food & Drink", type: 2, ...look, subCategories: [{ name: "Food", type: 2, parentId: "0", ...look }] }],
  },
});
await api("v1/accounts/add.json", {
  token, body: { name: "Touch n Go", category: 4, type: 1, ...look, currency: "MYR", balance: "10000", balanceTime: Math.floor(Date.now() / 1000) - 86400 },
});
console.log("ok  user, account and category created");

// MCP
const { token: mcpToken } = await api("v1/tokens/generate/mcp.json", { token, body: { password } });
await mcp(mcpToken, "initialize", { protocolVersion: "2025-06-18", capabilities: {}, clientInfo: { name: "smoke", version: "0" } });
const { tools } = await mcp(mcpToken, "tools/list");
console.log(`ok  MCP tools: ${tools.map((t) => t.name).join(", ")}`);
const call = (name, args) => mcp(mcpToken, "tools/call", { name, arguments: args });
await call("add_transaction", {
  type: "expense", time: new Date().toISOString(), category_name: "Food", account_name: "Touch n Go", amount: "12.34", comment: "smoke nasi lemak",
});
const day = 86400e3;
const found = JSON.stringify(await call("query_transactions", {
  start_time: new Date(Date.now() - day).toISOString(), end_time: new Date(Date.now() + day).toISOString(),
}));
assert(found.includes("12.34") && found.includes("smoke nasi lemak"), `transaction not returned: ${found}`);
console.log("ok  MCP added a transaction and read it back");
const badAuth = await fetch(`${base}/mcp`, {
  method: "POST", headers: { "Content-Type": "application/json", Authorization: "Bearer nope" },
  body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "tools/list" }),
});
assert(!(await badAuth.json()).result, "MCP accepted a bad token");
console.log("ok  MCP refuses a bad token");

// Receipt photo
const form = new FormData();
form.append("image", new Blob([await readFile(receipt)]), basename(receipt));
const started = Date.now();
const result = await api("v1/llm/transactions/recognize_receipt_image.json", { token, form });
console.log(`    photo result after ${((Date.now() - started) / 1000).toFixed(1)}s: ${JSON.stringify(result)}`);
// The web API uses the smallest unit (sen); MCP uses 12.34.
assert.equal(Number(result.sourceAmount), Math.round(expectedAmount * 100), "wrong amount read from the photo");
console.log("ok  photo became a prefilled transaction");
