{ config, lib, pkgs, noctalia-plugins, ... }:

let
  em680Power = pkgs.writeShellApplication {
    name = "em680-power";
    runtimeInputs = [ pkgs.ryzenadj pkgs.coreutils pkgs.gawk ];
    text = ''
      STATE_FILE="/run/em680-power.profile"
      BOOST_FILE="/sys/devices/system/cpu/cpufreq/boost"

      find_hwmon() {
        local target="$1"
        for d in /sys/class/hwmon/hwmon*; do
          if [ -r "$d/name" ] && [ "$(cat "$d/name")" = "$target" ]; then
            printf '%s\n' "$d"
            return 0
          fi
        done
        return 1
      }

      show_status() {
        local profile="unknown (BIOS default)"
        [ -r "$STATE_FILE" ] && profile="$(cat "$STATE_FILE")"
        local boost="?"
        [ -r "$BOOST_FILE" ] && boost="$(cat "$BOOST_FILE")"
        local ppt="?"
        local amd_hwmon=""
        if amd_hwmon="$(find_hwmon amdgpu)" && [ -r "$amd_hwmon/power1_input" ]; then
          ppt="$(awk '{printf "%.2f W", $1/1000000}' "$amd_hwmon/power1_input")"
        fi
        local tcpu="?"
        local cpu_hwmon=""
        if cpu_hwmon="$(find_hwmon k10temp)" && [ -r "$cpu_hwmon/temp1_input" ]; then
          tcpu="$(awk '{printf "%.1f C", $1/1000}' "$cpu_hwmon/temp1_input")"
        fi
        printf 'profile: %s\nboost:   %s\nAPU PPT: %s\nTcpu:    %s\n' "$profile" "$boost" "$ppt" "$tcpu"
      }

      mode="''${1:-status}"
      if [ "$mode" = "status" ]; then
        show_status
        exit 0
      fi

      if [ "$(id -u)" -ne 0 ]; then
        exec /run/wrappers/bin/sudo "$0" "$@"
      fi

      case "$mode" in
        safe)
          # Power-bank daily/compile sweet spot (~0% 1T loss, ~2-4% compile loss; passed 165x 300ms/5Hz shocks)
          ryzenadj \
            --stapm-limit=28000 --fast-limit=28000 --slow-limit=28000 \
            --vrm-current=36000 --vrmmax-current=42000 \
            --vrmsoc-current=15000 --vrmsocmax-current=18000
          echo 1 > "$BOOST_FILE"
          echo "safe (EDC 42A / TDC 36A / SoC 15-18A / PPT 28W)" > "$STATE_FILE"
          ;;
        eco)
          # Extra transient margin for low power-bank battery (<20%)
          ryzenadj \
            --stapm-limit=28000 --fast-limit=28000 --slow-limit=28000 \
            --vrm-current=30000 --vrmmax-current=35000 \
            --vrmsoc-current=12000 --vrmsocmax-current=15000
          echo 1 > "$BOOST_FILE"
          echo "eco (EDC 35A / TDC 30A / SoC 12-15A / PPT 28W)" > "$STATE_FILE"
          ;;
        full)
          # Wall-charger (120W) unlocked BIOS 2.17 profile
          ryzenadj \
            --stapm-limit=30000 --fast-limit=54000 --slow-limit=35000 \
            --vrm-current=55000 --vrmmax-current=90000 \
            --vrmsoc-current=25000 --vrmsocmax-current=35000
          echo 1 > "$BOOST_FILE"
          echo "full (BIOS 2.17 unlocked: Fast 54W / Slow 35W / STAPM 30W / EDC 90A)" > "$STATE_FILE"
          ;;
        *)
          echo "Usage: em680-power {safe|eco|full|status}" >&2
          exit 2
          ;;
      esac

      show_status
    '';
  };

  sunshineUmbrielDisplay = pkgs.writeShellApplication {
    name = "sunshine-umbriel-display";
    runtimeInputs = [ pkgs.jq pkgs.coreutils ];
    text = ''
      action="''${1:-start}"
      output_name="SUNSHINE"

      export XDG_RUNTIME_DIR="''${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
      find_socket() {
        if [ -n "''${UMBRIEL_SOCKET:-}" ] && [ -S "$UMBRIEL_SOCKET" ]; then
          return 0
        fi
        for sock in "$XDG_RUNTIME_DIR"/umbriel-*.sock; do
          if [ -S "$sock" ]; then
            export UMBRIEL_SOCKET="$sock"
            return 0
          fi
        done
        return 1
      }

      for _ in $(seq 1 30); do
        if find_socket; then
          break
        fi
        sleep 0.1
      done

      get_outputs_json() {
        umbriel outputs --json 2>/dev/null || printf '[]\n'
      }

      is_pos_int() {
        case "''${1:-}" in
          ""|*[!0-9]*) return 1 ;;
          *) [ "$1" -gt 0 ] ;;
        esac
      }

      case "$action" in
        start)
          w="''${SUNSHINE_CLIENT_WIDTH:-2752}"
          h="''${SUNSHINE_CLIENT_HEIGHT:-1548}"
          fps="''${SUNSHINE_CLIENT_FPS:-60}"
          is_pos_int "$w" || w=2752
          is_pos_int "$h" || h=1548
          is_pos_int "$fps" || fps=60

          outputs_json="$(get_outputs_json)"
          existing_match="$(
            jq -r --arg name "$output_name" --argjson w "$w" --argjson h "$h" --argjson fps "$fps" '
              [ .[] | select(.name == $name)
                | .modes[] | select(.current == true)
                | select(.width == $w and .height == $h and (((.refresh_mhz - ($fps * 1000)) | fabs) <= 1000))
              ] | length
            ' <<< "$outputs_json"
          )"
          if [ "$existing_match" -gt 0 ]; then
            exit 0
          fi

          has_existing="$(jq -r --arg name "$output_name" '[ .[] | select(.name == $name) ] | length' <<< "$outputs_json")"
          if [ "$has_existing" -gt 0 ]; then
            umbriel output-destroy "$output_name" >/dev/null 2>&1 || true
            sleep 0.2
          fi

          umbriel output-create "$output_name" "''${w}x''${h}@''${fps}" >/dev/null
          for _ in $(seq 1 20); do
            if jq -e --arg name "$output_name" 'any(.[]; .name == $name)' <<< "$(get_outputs_json)" >/dev/null 2>&1; then
              break
            fi
            sleep 0.1
          done
          sleep 0.3
          ;;
        stop)
          outputs_json="$(get_outputs_json)"
          other_count="$(jq -r --arg name "$output_name" '[ .[] | select(.name != $name) ] | length' <<< "$outputs_json")"
          if [ "$other_count" -gt 0 ]; then
            umbriel output-destroy "$output_name" >/dev/null 2>&1 || true
          fi
          ;;
        ensure-headless)
          outputs_json="$(get_outputs_json)"
          total_count="$(jq -r 'length' <<< "$outputs_json")"
          if [ "$total_count" -eq 0 ]; then
            umbriel output-create "$output_name" "2752x1548@60" >/dev/null
            for _ in $(seq 1 20); do
              if jq -e --arg name "$output_name" 'any(.[]; .name == $name)' <<< "$(get_outputs_json)" >/dev/null 2>&1; then
                break
              fi
              sleep 0.1
            done
            sleep 0.3
          fi
          ;;
        *)
          echo "Usage: sunshine-umbriel-display {start|stop|ensure-headless}" >&2
          exit 2
          ;;
      esac
    '';
  };
in
{

  imports = [ ./hardware-configuration.nix ];

  boot.loader.systemd-boot.enable = true;
  boot.loader.systemd-boot.configurationLimit = 10;
  boot.loader.efi.canTouchEfiVariables = true;

  networking.hostName = "em680";

  boot.kernelPackages = pkgs.linuxPackages_latest;

  hardware.bluetooth.enable = true;

  # Keep Intel Wi-Fi active while powered to avoid 20-30 ms streaming latency spikes.
  networking.networkmanager.wifi.powersave = false;
  boot.extraModprobeConfig = ''
    options iwlwifi power_save=0
    options iwlmvm power_scheme=1
  '';

  # Enable TCP BBR with fq pacing for better throughput and recovery over 5G/campus links.
  boot.kernelModules = [ "tcp_bbr" ];
  boot.kernel.sysctl = {
    "net.core.default_qdisc" = "fq";
    "net.ipv4.tcp_congestion_control" = "bbr";
  };

  # Clamp sub-millisecond VRM inrush current (EDC/TDC) on boot and resume so USB-C
  # power banks (e.g. CUKTECH 25 SE) do not trip UVP/OCP during bursty compiles,
  # while keeping full 4.7 GHz single-core boost and ~96-98% multi-core compile speed.
  environment.systemPackages = [
    pkgs.ryzenadj
    em680Power
    sunshineUmbrielDisplay
  ];

  systemd.services.em680-power-limit = {
    description = "Apply EM680 EDC/TDC power-bank transient current limit";
    wantedBy = [ "multi-user.target" "post-resume.target" ];
    after = [ "post-resume.target" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = false;
      ExecStart = "${em680Power}/bin/em680-power safe";
    };
  };

  # Grant PipeWire real-time SCHED_RR priority via rtkit so streaming audio
  # is not preempted by browser decoding or Sunshine shader threads.
  security.rtkit.enable = true;

  services.sunshine = {

    enable = true;
    autoStart = true;
    capSysAdmin = true;
    openFirewall = false;
  };

  # Ensure at least one Umbriel virtual output exists before Sunshine starts on
  # headless boots (0 physical monitors), while leaving desktop single-monitor
  # when a physical display is attached.
  systemd.user.services.sunshine.serviceConfig.ExecStartPre =
    "${sunshineUmbrielDisplay}/bin/sunshine-umbriel-display ensure-headless";

  # Grant Sunshine CAP_SYS_NICE (EGL high-priority context) and allow negative nice
  # values via RLIMIT_NICE so thread priority elevation still works after cap drop.
  security.wrappers.sunshine.capabilities = lib.mkForce "cap_sys_admin,cap_sys_nice+p";
  security.pam.loginLimits = [
    {
      domain = "lonvelyyy";
      type = "-";
      item = "nice";
      value = "-20";
    }
  ];
  systemd.services."user@".serviceConfig.LimitNICE = -20;

  networking.firewall.interfaces.wlp1s0 = {
    allowedTCPPorts = [ 3773 47984 47989 48010 ];
    allowedUDPPorts = [ 47998 47999 48000 48002 48010 ];
  };

  services.openssh = {
    enable = true;
    settings = {
      PermitRootLogin = "no";
      PasswordAuthentication = true;
    };
  };

  programs.umbriel.enable = true;

  xdg.portal.config.umbriel = {
    default = [ "umbriel" "gtk" ];
    "org.freedesktop.impl.portal.FileChooser" = [ "luciole" "gtk" ];
    "org.freedesktop.impl.portal.Secret" = [ "gnome-keyring" ];
  };

  home-manager.users.lonvelyyy = {
    home.packages = with pkgs; [
      # Viewing, playback and streaming
      swayimg
      cliamp
      moonlight-qt

      # Screen recording
      gpu-screen-recorder
      slurp

      # Image and video editing
      pinta
      imagemagick
      kdePackages.kdenlive

      # Media conversion and downloads
      ffmpeg
      yt-dlp
    ];

    programs.mpv = {
      enable = true;
      config = {
        hwdec = "auto-safe";
        vo = "gpu-next";
        gpu-context = "wayland";
      };
    };

    xdg.mimeApps.defaultApplications = {
      "image/bmp" = "swayimg.desktop";
      "image/gif" = "swayimg.desktop";
      "image/jpeg" = "swayimg.desktop";
      "image/png" = "swayimg.desktop";
      "image/tiff" = "swayimg.desktop";
      "image/webp" = "swayimg.desktop";

      "video/mp4" = "mpv.desktop";
      "video/mpeg" = "mpv.desktop";
      "video/ogg" = "mpv.desktop";
      "video/quicktime" = "mpv.desktop";
      "video/webm" = "mpv.desktop";
      "video/x-matroska" = "mpv.desktop";
      "video/x-ms-wmv" = "mpv.desktop";
      "video/x-msvideo" = "mpv.desktop";
    };

    programs.obs-studio.enable = true;
    xdg.dataFile."noctalia/plugins/screen_recorder".source = "${noctalia-plugins}/screen_recorder";

    programs.noctalia.settings = {
      plugins.enabled = [ "noctalia/screen_recorder" ];
      widget.screen-recorder.type = "noctalia/screen_recorder:recorder";
      bar.default.end = [
        "media"
        "tray"
        "notifications"
        "clipboard"
        "network"
        "bluetooth"
        "volume"
        "brightness"
        "battery"
        "screen-recorder"
        "control-center"
        "session"
      ];
    };
  };

  services.displayManager.noctalia-greeter = {
    enable = true;
    passwordless-sync-users = [ "lonvelyyy" ];
  };

  services.greetd = {
    enable = true;

    settings = {
      initial_session = {
        command = "${config.programs.umbriel.package}/bin/start-umbriel";
        user = "lonvelyyy";
      };
      default_session.user = "greeter";
    };
  };

  users.users."lonvelyyy" = {
    isNormalUser = true;
    description = "lonvelyyy";
    extraGroups = [ "networkmanager" "wheel" "uinput" ];
    packages = with pkgs; [];
  };

  security.sudo.extraRules = [
    {
      users = [ "lonvelyyy" ];
      commands = [
        {
          command = "ALL";
          options = [ "NOPASSWD" ];
        }
      ];
    }
  ];

  system.stateVersion = "26.05";
}
