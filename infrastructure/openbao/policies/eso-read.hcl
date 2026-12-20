# ESO darf alle Secrets der KV-v2-Engine "secret" lesen, aber nichts schreiben
path "secret/data/*" {
  capabilities = ["read"]
}

path "secret/metadata/*" {
  capabilities = ["read", "list"]
}
