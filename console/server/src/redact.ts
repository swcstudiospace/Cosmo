// Secret redaction for the views peers can read. Each pattern is linear over
// long input: a repeated class is either bounded by a lookbehind or follows a
// lookbehind that allows one start per run.

const KEYWORD = "(?:token|secret|password|passwd|passphrase|api[-_]?key)";

// Words that extend a keyword into a longer name: "secret key", "token value".
const TAIL = "(?:access|key|value|code|phrase|confirmation)";

// A key name carrying a keyword as a whole part: DB_PASSWORD, client_secret,
// OPENAI_API_KEY, secretKey — not "secretary" or "tokens". The lookahead is
// atomic, so the scan stays linear; "api key" is the one name with a space.
const NAME = `(?:(?<![A-Za-z0-9])api key|(?<![\\w-])(?=[\\w-]*?${KEYWORD}(?:[_-]|(?:access)?(?:key|value|\\d+)?(?![\\w-])))[\\w-]+)(?: ${TAIL}(?![\\w-])){0,2}`;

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

// "Bearer" is followed by a token far more often than by prose, so only the
// words that follow it in prose stay, however short a credential may be.
const BEARER_PROSE =
  /^(?:tokens?|auth|authentication|authorization|header|scheme|of|is|was|for|to|in|and|or|the|a|an)$/i;

function redactBearerValue(value: string): string {
  const word = value.replace(/[.,;:!?)\]}"']+$/, "");
  const plain = word === "" || BEARER_PROSE.test(word);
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
const ASSIGNMENT = new RegExp(
  `${NAME}(?:\\\\?["'])?\\s*[:=]\\s*${VALUE}`,
  "gi",
);
// An unquoted password may hold spaces, so it runs to the end of the line,
// also under a longer name: password_confirmation, passwordValue, PASSWORD_1.
// Other credentials cannot, and keep the text that follows them.
const SPACED_VALUE = new RegExp(
  `(?![\\\\"'\\s])(?<=(?:password|passwd|passphrase)(?:[ _-]?${TAIL}|[_-]?\\d+){0,2}(?:\\\\?["'])?[ \\t]*[:=][ \\t]*)[^\\r\\n]+`,
  "gi",
);
// A keyword as it is written in a sentence, with up to two words extending it.
const SPOKEN = `${KEYWORD.replace("[-_]?", "[-_ ]?")}(?:\\s+${TAIL}){0,2}`;
// "password hunter2", "token is abc123".
const PROSE = new RegExp(
  `(?=\\S)(?<=${SPOKEN}\\s+(?:(?:is|was)\\s+)?)(?:"[^"\\n]*"|'[^'\\n]*'|[^\\s"']+)`,
  "gi",
);
// "password <word>" names the password and "token is <word>" states the value,
// so the word goes, credential-shaped or not, unless it only continues a
// sentence. No word boundary: DB_PASSWORD, PGPASSWORD.
const NAMED_WORD = new RegExp(
  `(?=[^\\s"'])(?<=(?:password|passwd)[ \\t]+|${SPOKEN}\\s+(?:is|was)\\s+)[^\\s"']+`,
  "gi",
);
const NAMED_PROSE =
  /^(?:is|was|are|were|reset|resets|required|field|manager|policy|protected|protection|change|changed|expired|expiry|for|to|of|and|or|in|on|the|a|an|must|should|can|will|has|file|hash|hashing|prompt|auth|authentication|login|strength|length|rules?|rotation|storage|flow|page|form|check|validation|not|no|now|still|missing|invalid|incorrect|wrong|valid|revoked|rotated|set|unset|empty|stored|used|optional)$/i;

function redactNamedWord(value: string): string {
  if (value.startsWith("[redacted]")) return value;
  const word = value.replace(/[.,;:!?)\]}]+$/, "");
  return word === "" || NAMED_PROSE.test(word)
    ? value
    : `[redacted]${value.slice(word.length)}`;
}

export function redactSecrets(text: string): string {
  let out = text;
  for (const pattern of WHOLE_PATTERNS)
    out = out.replace(pattern, "[redacted]");
  return out
    .replace(BEARER, redactBearerValue)
    .replace(SPACED_VALUE, "[redacted]")
    .replace(ASSIGNMENT, "[redacted]")
    .replace(PROSE, redactProseValue)
    .replace(NAMED_WORD, redactNamedWord);
}
