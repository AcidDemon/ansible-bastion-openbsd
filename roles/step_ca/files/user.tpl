{
  "type": {{ toJson .Type }},
  "keyId": {{ toJson .KeyID }},
  "principals": {{ toJson .Token.ssh_principals }},
  "extensions": {
    "permit-pty": "",
    "permit-user-rc": "",
    "permit-agent-forwarding": "",
    "permit-port-forwarding": ""
  },
  "criticalOptions": {{ toJson .CriticalOptions }}
}
