import { describe, expect, test } from "bun:test";
import { redactSecrets } from "./redact";

describe("redactSecrets", () => {
  // [input, the parts that must not survive]
  test.each<[string, ...string[]]>([
    ["https://user:hunter2@host/x", "user", "hunter2"],
    ["https://ghx0123abc@github.com/owner/repo", "ghx0123abc"],
    ["https://:hunter2@host", "hunter2"],
    ["postgres://admin:p@ss?w#rd@db:5432/x", "admin", "ss?w#rd"],
    ["password=hunter2", "hunter2"],
    ["DB_PASSWORD: hunter2", "hunter2"],
    ["DB_PASSWORD hunter2", "hunter2"],
    [
      "NATS_TOKEN=abc OPENAI_API_KEY=def client_secret=ghi",
      "abc",
      "def",
      "ghi",
    ],
    ["secretKey = abc", "abc"],
    ['token = "two words here"', "two", "words", "here"],
    ["api_key: 'two words'", "two", "words"],
    ['"api key": "abc 123"', "abc", "123"],
    ['{"token": "abc"}', "abc"],
    ['{\\"token\\": \\"abc def\\"}', "abc", "def"],
    ['password="cut off before the', "cut", "before"],
    ["api_key: Bearer tok-fff", "tok-fff"],
    ["send Bearer eyJhbGciOi.eyJzdWIi.sig", "eyJ", "sig"],
    ["Authorization: Basic dXNlcjpwdw==", "dXNlcjpwdw"],
    ["password is SuperSecret", "SuperSecret"],
    ['"secret key": abc123', "abc123"],
    ['"access token": abc123', "abc123"],
    ["token value = abc123", "abc123"],
    ["api key value: abc123", "abc123"],
    ["the secret key is abc123", "abc123"],
    ["Bearer abcdefghij", "abcdefghij"],
    ["passwd abc123", "abc123"],
    ["the token is abc123.", "abc123"],
    ["secret is abc123", "abc123"],
    ["api key is abc123", "abc123"],
    ['password is "two words"', "two", "words"],
    ["the db password hunter", "hunter"],
    ['{"SecretAccessKey": "wJalrXUtnFEMI"}', "wJalrXUtnFEMI"],
    ["secretAccessKey=wJalrXUtnFEMI", "wJalrXUtnFEMI"],
    ["Password confirmation: Hunter2x", "Hunter2x"],
    ["Password swordfish.", "swordfish"],
    ["DB_PASSWORD hunter", "hunter"],
    ["PGPASSWORD hunter", "hunter"],
    ["password: correct horse battery", "correct", "horse", "battery"],
    ["DB_PASSPHRASE=correct horse, battery", "horse", "battery"],
    ["password_confirmation: correct horse battery", "horse", "battery"],
    ["PASSWORD_1=correct horse battery", "horse", "battery"],
    ["aws secret access key: abc123", "abc123"],
    ["aws secret access key is abc123", "abc123"],
    ["password is hunter", "hunter"],
    ["the token is swordfish.", "swordfish"],
    ["api key is hunter", "hunter"],
    ["send Bearer sword", "sword"],
  ])("hides the secret in %p", (input, ...secrets) => {
    const out = redactSecrets(input);
    expect(out).toContain("[redacted]");
    for (const secret of secrets) expect(out).not.toContain(secret);
  });

  test.each([
    "Ship the password reset flow",
    "The token budget is exceeded",
    "secret scanning is enabled",
    "the token is expired",
    "the token was not stored",
    "password is required",
    "the bearer of bad news",
    "Send it as a Bearer token.",
    "secretary: Bob",
    "the task-management board",
    "tokens: 1200",
    "tokenStoredInSpace: false",
    "see https://example.com/a@b and mail ops@example.com",
    "api key rotation runs on 2026-01-01",
  ])("leaves %p alone", (text) => {
    expect(redactSecrets(text)).toBe(text);
  });

  test("keeps the text after a token or a next-line password", () => {
    expect(redactSecrets("token: abc123 expired")).toBe("[redacted] expired");
    expect(redactSecrets("password: two words\nretry tomorrow")).toBe(
      "[redacted]\nretry tomorrow",
    );
  });

  test("stays linear on long hostile input", () => {
    const inputs = [
      "token-".repeat(20_000),
      "a.".repeat(50_000),
      `password${" ".repeat(50_000)}`,
      `password:${" ".repeat(50_000)}`,
      "password:".repeat(20_000),
      "://".repeat(20_000),
    ];
    const start = performance.now();
    for (const input of inputs) redactSecrets(input);
    expect(performance.now() - start).toBeLessThan(2_000);
  });
});
