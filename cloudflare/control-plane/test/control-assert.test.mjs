import assert from "node:assert/strict";
import { createHash, createPublicKey, generateKeyPairSync, sign as nodeSign, verify as nodeVerify } from "node:crypto";
import { test } from "node:test";

import worker from "../src/index.ts";
import {
  controlHeaders,
  CONTROL_ASSERTION_HEADER,
  CONTROL_ACTS,
  hasControlSigningKey,
  signControlAssertion,
} from "../src/control_assert.ts";
import { makeEnv } from "./helpers.mjs";

function generateSigningKeyMaterial() {
  const { privateKey } = generateKeyPairSync("ed25519");
  // PKCS8 DER -> base64 (the format CONTROL_SIGNING_KEY expects).
  const pkcs8 = privateKey.export({ type: "pkcs8", format: "der" });
  return {
    material: Buffer.from(pkcs8).toString("base64"),
    privateKey,
  };
}

function b64urlToBuffer(value) {
  return Buffer.from(value, "base64url");
}

function decodeSegment(segment) {
  return JSON.parse(b64urlToBuffer(segment).toString("utf8"));
}

test("signControlAssertion produces a verifiable compact JWS bound to the request", async () => {
  const { material, privateKey } = generateSigningKeyMaterial();
  const env = makeEnv({ CONTROL_SIGNING_KEY: material });
  assert.equal(await hasControlSigningKey(env), true);

  const body = JSON.stringify({ token: "t", ttl_seconds: 60 });
  const { token, claims } = await signControlAssertion(env, {
    act: CONTROL_ACTS.tokenActivate,
    runnerId: "runner-1",
    method: "POST",
    path: "/api/v1/infra/token/activate",
    body,
  });

  const [headerB64, payloadB64, signatureB64] = token.split(".");
  const header = decodeSegment(headerB64);
  assert.equal(header.alg, "EdDSA");
  assert.equal(header.typ, "JWT");

  const signingInput = Buffer.from(`${headerB64}.${payloadB64}`);
  const valid = nodeVerify(null, signingInput, createPublicKey(privateKey), b64urlToBuffer(signatureB64));
  assert.equal(valid, true);

  assert.equal(claims.iss, "dhira-control");
  assert.equal(claims.aud, "dhira-backend");
  assert.equal(claims.act, "token.activate");
  assert.equal(claims.runner_id, "runner-1");
  assert.equal(claims.method, "POST");
  assert.equal(claims.path, "/api/v1/infra/token/activate");
  assert.equal(claims.body_hash, createHash("sha256").update(body).digest("hex"));
  assert.ok(claims.exp - claims.iat >= 15 && claims.exp - claims.iat <= 600);
});

test("controlHeaders falls back to the legacy bearer token without a signing key", async () => {
  const env = makeEnv({}); // no CONTROL_SIGNING_KEY; helpers set ADMIN_TOKEN
  const headers = await controlHeaders(env, { act: CONTROL_ACTS.activityRead });
  assert.equal(headers.Authorization, "Bearer test-admin-token");
  assert.equal(CONTROL_ASSERTION_HEADER in headers, false);
});

test("controlHeaders raises when neither signing key nor admin token exists", async () => {
  const env = makeEnv({ ADMIN_TOKEN: "" });
  await assert.rejects(
    () => controlHeaders(env, { act: CONTROL_ACTS.activityRead }),
    /Neither CONTROL_SIGNING_KEY nor ADMIN_TOKEN/,
  );
});

test("public JWK endpoint serves the verifying key only", async () => {
  const { material, privateKey } = generateSigningKeyMaterial();
  const env = makeEnv({ CONTROL_SIGNING_KEY: material, CONTROL_SIGNING_KEY_ID: "test-key-1" });
  const response = await worker.fetch(
    new Request("https://control.example/api/v1/infra/control/pubkey", { method: "GET" }),
    env,
    { waitUntil() {}, passThroughOnException() {} },
  );
  assert.equal(response.status, 200);
  const body = await response.json();
  assert.equal(body.ok, true);
  assert.equal(body.jwk.kty, "OKP");
  assert.equal(body.jwk.crv, "Ed25519");
  assert.equal(body.jwk.kid, "test-key-1");
  assert.equal(body.jwk.d, undefined, "private key material must never be served");

  // The exported JWK corresponds to the same key pair: a probe signature made
  // with the private key verifies against the JWK-derived public key.
  const jwkPublicKey = createPublicKey({ key: body.jwk, format: "jwk" });
  const probe = Buffer.from("control-assert-probe");
  const probeSignature = nodeSign(null, probe, privateKey);
  assert.equal(nodeVerify(null, probe, jwkPublicKey, probeSignature), true);
});

test("pubkey endpoint returns 404 when no signing key is configured", async () => {
  const env = makeEnv({});
  const response = await worker.fetch(
    new Request("https://control.example/api/v1/infra/control/pubkey", { method: "GET" }),
    env,
    { waitUntil() {}, passThroughOnException() {} },
  );
  assert.equal(response.status, 404);
});
