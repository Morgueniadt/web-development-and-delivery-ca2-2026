import assert from "node:assert/strict";
import { after, before, test } from "node:test";
import app from "../src/app.js";
import config from "../src/config.js";

let server;
let baseUrl;

before(async () => {
  server = app.listen(0);
  await new Promise((resolve, reject) => {
    server.once("listening", resolve);
    server.once("error", reject);
  });
  baseUrl = `http://127.0.0.1:${server.address().port}`;
});

after(async () => {
  await new Promise((resolve, reject) => {
    server.close((error) => (error ? reject(error) : resolve()));
  });
});

async function postJson(path, body) {
  return fetch(`${baseUrl}${path}`, {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify(body),
  });
}

test("login is rate limited by client IP and normalized email", async () => {
  const attempts = config.AUTH_LOGIN_RATE_LIMIT + 1;
  const responses = [];

  for (let attempt = 0; attempt < attempts; attempt += 1) {
    responses.push(
      await postJson("/api/auth/login", {
        email: " RATE-LIMIT@example.com ",
        password: "",
      }),
    );
  }

  assert.ok(
    responses.slice(0, -1).every((response) => response.status === 400),
  );
  assert.equal(responses.at(-1).status, 429);
  assert.deepEqual(await responses.at(-1).json(), {
    error: "Too many requests. Please try again later.",
  });
});

test("registration is rate limited by client IP", async () => {
  const attempts = config.AUTH_REGISTER_RATE_LIMIT + 1;
  const responses = [];

  for (let attempt = 0; attempt < attempts; attempt += 1) {
    responses.push(await postJson("/api/auth/register", {}));
  }

  assert.ok(
    responses.slice(0, -1).every((response) => response.status === 400),
  );
  assert.equal(responses.at(-1).status, 429);
});
