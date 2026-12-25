# Off-AWS encrypted mirror of Rauthy's S3 database backups (auth.sokoly.systems).
#
# Pulls backups using a read-only IAM user (`infra-auth-backup-mirror-<env>`:
# `s3:ListBucket` + `s3:GetObject` only — no write/delete access to AWS).
# Objects stay encrypted at rest under Rauthy's `ENC_KEYS`.
#
# Default is append-only (`deleteRemoved = false`) so a compromised or wiped
# bucket cannot erase the local copy on this hypervisor.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.local.proxmox.authBackupMirror;

  syncScript = pkgs.writeShellApplication {
    name = "auth-backup-mirror-sync";
    runtimeInputs = [
      pkgs.awscli2
      pkgs.coreutils
      pkgs.findutils
    ];
    text = ''
      bucket=${lib.escapeShellArg cfg.bucket}
      region=${lib.escapeShellArg cfg.region}
      dest=${lib.escapeShellArg cfg.destination}
      delete_removed=${if cfg.deleteRemoved then "1" else "0"}

      sync_args=(--no-progress --region "$region")
      if [ "$delete_removed" -eq 1 ]; then
        sync_args+=(--delete)
      fi

      aws s3 sync "''${sync_args[@]}" "s3://$bucket" "$dest"

      count="$(find "$dest" -type f | wc -l)"
      newest="$(find "$dest" -type f -printf '%T@ %p\n' | sort -rn | head -n 1 || true)"
      echo "auth-backup-mirror: synced s3://$bucket -> $dest ($count files)"
      if [ -n "$newest" ]; then
        echo "auth-backup-mirror: newest file: ''${newest#* }"
      fi
    '';
  };
in
{
  options.local.proxmox.authBackupMirror = {
    enable = lib.mkEnableOption "off-AWS encrypted mirror of auth.sokoly.systems S3 backups";

    bucket = lib.mkOption {
      type = lib.types.str;
      example = "sokoly-auth-backup-production";
      description = "Source S3 bucket holding Rauthy's encrypted database backups.";
    };

    region = lib.mkOption {
      type = lib.types.str;
      default = "us-east-2";
      description = "AWS region of the source S3 bucket.";
    };

    destination = lib.mkOption {
      type = lib.types.str;
      default = "/var/lib/auth-backup-mirror";
      description = "Local directory on the hypervisor storing mirrored backups.";
    };

    credentialsEnvFile = lib.mkOption {
      type = lib.types.str;
      example = "/run/secrets/auth-backup-mirror.env";
      description = ''
        Runtime environment file (e.g. sops-nix secret/template, 0400) with
        AWS_ACCESS_KEY_ID and AWS_SECRET_ACCESS_KEY for the read-only
        `infra-auth-backup-mirror-<env>` IAM user.
      '';
    };

    onCalendar = lib.mkOption {
      type = lib.types.str;
      default = "*-*-* 04,10,16,22:15:00";
      description = "Systemd timer schedule (UTC); defaults to 4x/day starting after Rauthy's 02:30 UTC backup.";
    };

    deleteRemoved = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Pass `--delete` to `aws s3 sync`. Defaults to false (append-only) so
        deletions in S3 cannot wipe the local off-AWS mirror.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    users.users.auth-backup-mirror = {
      isSystemUser = true;
      group = "auth-backup-mirror";
      home = cfg.destination;
    };
    users.groups.auth-backup-mirror = { };

    systemd = {
      tmpfiles.rules = [
        "d ${cfg.destination} 0750 auth-backup-mirror auth-backup-mirror -"
      ];

      services.auth-backup-mirror = {
        description = "Mirror encrypted auth.sokoly.systems backups from S3";
        after = [ "network-online.target" ];
        wants = [ "network-online.target" ];
        serviceConfig = {
          Type = "oneshot";
          User = "auth-backup-mirror";
          Group = "auth-backup-mirror";
          EnvironmentFile = cfg.credentialsEnvFile;
          ExecStart = lib.getExe syncScript;
          NoNewPrivileges = true;
          ProtectSystem = "strict";
          ProtectHome = true;
          PrivateTmp = true;
          ReadWritePaths = [ cfg.destination ];
        };
      };

      timers.auth-backup-mirror = {
        description = "Periodic mirror of encrypted auth.sokoly.systems S3 backups";
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnCalendar = cfg.onCalendar;
          Persistent = true;
          RandomizedDelaySec = "15m";
        };
      };
    };
  };
}
