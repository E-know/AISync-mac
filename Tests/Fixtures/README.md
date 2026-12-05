# Compatibility fixtures

All values are synthetic. No user home settings were read or copied.

- `Codex/toml-roundtrip-input.toml`: adversarial TOML syntax and dummy destination secret, not a claim every key is accepted by Codex.
- `Codex/toml-roundtrip-output.toml`: actual TOMLKit 0.6.0 serialization after changing only the selected command to `uvx`. Semantic tree equality passed; comments are absent as expected.
- `Claude/user-config.synthetic.json`: user MCP selection versus account/project/unknown data preservation input. No adapter has run against it yet.
- `Claude/plugin-action-output.synthetic.txt`: progress plus final JSON line, for action-result parsing; not actual installed-plugin list output.
- `Portable/mcp.synthetic.json`: proposed portable binding fixture, not a provider format or finalized application schema.

Never export the dummy destination secret or dummy account value into a real sync snapshot. Unknown fields must block incomplete server restoration instead of being silently omitted.
