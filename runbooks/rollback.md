# Rollback

The migration to Proxmox-on-NixOS is a wipe-and-reinstall, so rollback is
**reinstall-the-old-stack-from-backup**, not a `nixos-rebuild --rollback`.

## Pre-cutover (Phase 0–2): trivial
Nothing has changed on yesod. Abandon the plan; the spare-box work is
disposable.

## During / after cutover
1. Reinstall stock Proxmox VE (same 9.x ISO used originally).
2. Restore `/etc/pve` from the Phase-2 export (storage.cfg, mapping/pci.cfg,
   firewall, user.cfg).
3. Recreate storages if needed (`pvesm`), then `qmrestore` each guest from
   the alexandria `vzdump` backups.
4. Bring up `auth-00` last; confirm OIDC/login before declaring done.

## Break-glass
`root@pam` on Proxmox is retained throughout — the identity stack
(`auth-00`) is the *login* IdP, never the only recovery path. If auth-00 is
down, log in to Proxmox directly as `root@pam`.

## Prerequisite for any rollback
Phase-2 backups must exist **and have been test-restored** before cutover
begins. No verified backup ⇒ do not cut over.
