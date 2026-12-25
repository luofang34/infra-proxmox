# secrets/

sops-nix encrypted secrets for the hypervisor deployment. **Never plaintext.**

- `.sops.yaml` — recipients + creation rules. Copy from `.sops.yaml.example`
  and fill real age keys before the first encrypted commit.
- `yesod/` — per-host secrets (e.g. NFS/RDMA credentials, any API tokens),
  encrypted to `[operator_fang, host_yesod]`.

The host key is the node's SSH host key converted to age via `ssh-to-age`;
sops-nix decrypts at activation. See `infra-auth/runbooks/rotate-secrets.md`
for the rotation procedure — the mechanism is identical here.
