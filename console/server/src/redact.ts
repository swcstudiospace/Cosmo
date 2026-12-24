// Secret redaction for the views peers can read. Each pattern is linear over
// long input: a repeated class is either bounded by a lookbehind or follows a
// lookbehind that allows one start per run.

const KEYWORD = "(?:token|secret|password|passwd|passphrase|api[-_]?key)";

// A key name carrying a keyword as a whole part: DB_PASSWORD, client_secret,
// OPENAI_API_KEY, secretKey — not "secretary" or "tokens". The lookahead is
// atomic, so the scan stays linear; "api key" is the one name with a space.
const NAME = `(?:(?<![A-Za-z0-9])api key|(?<![\\w-])(?=[\\w-]*?${KEYWORD}(?:[_-]|(?:key|value|\\d+)?(?![\\w-])))[\\w-]+)`;

// Quoted values may hold spaces; an unterminated quote redacts to line end.
const VALUE = `(?:\\\\"[^"\\\\\\n]*(?:\\\\")?|"(?:[^"\\\\\\n]|\\\\.)*"?|'(?:[^'\\\\\\n]|\\\\.)*'?|\\S+)`;

// Without a ":" or "=" the next word is often prose ("password reset"), so
// only one that looks like a credential is redacted: a digit, a symbol or a
// capital inside the word.
const CREDENTIAL = /\d|[!@#$%^&*+=~]|[a-z][A-Z]/;

function redactProseValue(value: string): string {
  if (value.startsWith('"') || value.startsWith("'")) return "[redacted]";
  const word = value.replace(/[.,;:!?)\]}]+$/, "");
  return word.length >= 4 && CREDENTIAL.test(word)
    ? `[redacted]${value.slice(word.length)}`
    : value;
}

// "Bearer" is followed by a token far more often than by prose, so anything
// that is not a short plain word goes.
function redactBearerValue(value: string): string {
  const word = value.replace(/[.,;:!?)\]}"']+$/, "");
  const plain = /^[A-Za-z]?[a-z]*$/.test(word) && word.length < 16;
  return plain ? value : `[redacted]${value.slice(word.length)}`;
}

const WHOLE_PATTERNS: RegExp[] = [
  /\bsk-[A-Za-z0-9_-]{6,}/g,
  /ghp_[A-Za-z0-9]{6,}/g,
  /gho_[A-Za-z0-9]{6,}/g,
  /github_pat_[A-Za-z0-9_]{6,}/g,
  /xox[bpas]-[A-Za-z0-9-]{6,}/g,
  /AKIA[0-9A-Z]{12,}/g,
  // An unterminated block (cut off where it was stored) redacts to the end.
  /-----BEGIN [A-Z ]*PRIVATE KEY-----[\s\S]*?(?:-----END [A-Z ]*PRIVATE KEY-----|$)/g,
  /\bauthorization\s*:\s*(bearer|basic)\s+\S+/gi,
  // URL userinfo, with or without a password. A lookbehind on "://" rather
  // than a scheme match, which backtracks quadratically over dotted text.
  /(?<=:\/\/)(?:[^\s/?#:@]*:[^\s/]*@|[^\s/?#]*@)/g,
];

// Matches only the value after "Bearer", so the word itself survives for the
// key=value pattern: `api_key: Bearer …` must not leave the token behind.
const BEARER = /(?=\S)(?<=\bbearer\s+["']?)[^\s"']+/gi;
// key=value and "key": "value".
const ASSIGNMENT = new RegExp(`${NAME}(?:\\\\?["'])?\\s*[:=]\\s*${VALUE}`, "gi");
// "password hunter2", "token is abc123".
const PROSE = new RegExp(
  `(?=\\S)(?<=${KEYWORD.replace("[-_]?", "[-_ ]?")}\\s+(?:(?:is|was)\\s+)?)(?:"[^"\\n]*"|'[^'\\n]*'|[^\\s"']+)`,
  "gi",
);

export function redactSecrets(text: string): string {
  let out = text;
  for (const pattern of WHOLE_PATTERNS) out = out.replace(pattern, "[redacted]");
  return out
    .replace(BEARER, redactBearerValue)
    .replace(ASSIGNMENT, "[redacted]")
    .replace(PROSE, redactProseValue);
}
