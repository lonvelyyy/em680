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
    runtimeInputs = [ pkgs.jq pkgs.coreutils pkgs.util-linux ];
    text = ''
      action="''${1:-start}"
      output_name="SUNSHINE"
      virtual_width=2560
      virtual_height=1440

      export PATH="/run/current-system/sw/bin:''${PATH:-}"
      export XDG_RUNTIME_DIR="''${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
      lock_file="$XDG_RUNTIME_DIR/sunshine-umbriel-display.lock"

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

      if ! find_socket; then
        if [ "$action" = "watch" ]; then
          exit 1
        fi
        exit 0
      fi

      get_outputs_json() {
        umbriel outputs --json 2>/dev/null || printf '[]\n'
      }

      is_pos_int() {
        case "''${1:-}" in
          ""|*[!0-9]*) return 1 ;;
          *) [ "$1" -gt 0 ] ;;
        esac
      }

      is_safe_output_name() {
        case "''${1:-}" in
          ""|*[!A-Za-z0-9_-]*) return 1 ;;
          *) return 0 ;;
        esac
      }

      normalize_enabled_positions() {
        local outputs_json min_x min_y other nx ny
        outputs_json="$(get_outputs_json)"
        min_x="$(jq -r '[ .[] | select(.enabled == true) | (.position.x // 0) ] | min // 0' <<< "$outputs_json")"
        min_y="$(jq -r '[ .[] | select(.enabled == true) | (.position.y // 0) ] | min // 0' <<< "$outputs_json")"
        if [ "$min_x" -eq 0 ] && [ "$min_y" -eq 0 ]; then
          return 0
        fi

        while IFS=$'\t' read -r other nx ny; do
          [ -n "$other" ] || continue
          is_safe_output_name "$other" || continue
          umbriel config set "output.''${other}.position" "[$nx, $ny]" >/dev/null 2>&1 || true
          umbriel config unset "output.''${other}.position" >/dev/null 2>&1 || true
        done < <(
          jq -r --argjson mx "$min_x" --argjson my "$min_y" '
            .[] | select(.enabled == true)
            | [.name, ((.position.x // 0) - $mx), ((.position.y // 0) - $my)] | @tsv
          ' <<< "$outputs_json"
        )
      }

      ensure_virtual_output() {
        local fps="''${1:-60}"
        local outputs_json has_existing existing_match

        outputs_json="$(get_outputs_json)"
        has_existing="$(jq -r --arg name "$output_name" '[ .[] | select(.name == $name) ] | length' <<< "$outputs_json")"

        if [ "$has_existing" -gt 0 ]; then
          if jq -e --arg name "$output_name" 'any(.[]; .name == $name and .enabled == false)' <<< "$outputs_json" >/dev/null 2>&1; then
            umbriel config unset "output.''${output_name}.enabled" >/dev/null 2>&1 || true
            umbriel msg output-enable "$output_name" >/dev/null 2>&1 || true
          fi
          existing_match="$(
            jq -r --arg name "$output_name" --argjson w "$virtual_width" --argjson h "$virtual_height" --argjson fps "$fps" '
              [ .[] | select(.name == $name)
                | .modes[] | select(.current == true)
                | select(.width == $w and .height == $h and (((.refresh_mhz - ($fps * 1000)) | fabs) <= 1000))
              ] | length
            ' <<< "$outputs_json"
          )"
          if [ "$existing_match" -eq 0 ]; then
            umbriel config set "output.''${output_name}.mode" "\"''${virtual_width}x''${virtual_height}@''${fps}\"" >/dev/null
          fi
        else
          umbriel config unset "output.''${output_name}.mode" >/dev/null 2>&1 || true
          umbriel output-create "$output_name" "''${virtual_width}x''${virtual_height}@''${fps}" >/dev/null
          for _ in $(seq 1 20); do
            if jq -e --arg name "$output_name" 'any(.[]; .name == $name and .enabled == true)' <<< "$(get_outputs_json)" >/dev/null 2>&1; then
              break
            fi
            sleep 0.1
          done
        fi

        umbriel config set "output.''${output_name}.position" "[0, 0]" >/dev/null 2>&1 || true
      }

      destroy_virtual_output() {
        local outputs_json has_sunshine
        outputs_json="$(get_outputs_json)"
        has_sunshine="$(jq -r --arg name "$output_name" '[ .[] | select(.name == $name) ] | length' <<< "$outputs_json")"
        if [ "$has_sunshine" -gt 0 ]; then
          umbriel output-destroy "$output_name" >/dev/null 2>&1 || true
          for _ in $(seq 1 15); do
            if ! jq -e --arg name "$output_name" 'any(.[]; .name == $name)' <<< "$(get_outputs_json)" >/dev/null 2>&1; then
              break
            fi
            sleep 0.1
          done
        fi
        umbriel config unset "output.''${output_name}.mode" >/dev/null 2>&1 || true
        umbriel config unset "output.''${output_name}.position" >/dev/null 2>&1 || true
      }

      do_start() {
        local outputs_json enabled_others fps
        outputs_json="$(get_outputs_json)"
        enabled_others="$(jq -r --arg name "$output_name" '[ .[] | select(.name != $name and .enabled == true) ] | length' <<< "$outputs_json")"

        if [ "$enabled_others" -gt 0 ]; then
          # Physical display is attached: stream it directly and remove any stray virtual display.
          destroy_virtual_output
          normalize_enabled_positions
          return 0
        fi

        # Headless mode: ensure SUNSHINE virtual display at 2560x1440 with client-requested FPS.
        fps="''${SUNSHINE_CLIENT_FPS:-60}"
        is_pos_int "$fps" || fps=60
        ensure_virtual_output "$fps"
        sleep 0.3
      }

      do_stop() {
        local outputs_json enabled_others
        outputs_json="$(get_outputs_json)"
        enabled_others="$(jq -r --arg name "$output_name" '[ .[] | select(.name != $name and .enabled == true) ] | length' <<< "$outputs_json")"
        if [ "$enabled_others" -gt 0 ]; then
          destroy_virtual_output
          normalize_enabled_positions
        fi
      }

      do_ensure_headless() {
        local outputs_json enabled_count
        outputs_json="$(get_outputs_json)"
        enabled_count="$(jq -r '[ .[] | select(.enabled == true) ] | length' <<< "$outputs_json")"
        if [ "$enabled_count" -eq 0 ]; then
          ensure_virtual_output 60
          sleep 0.3
        fi
      }

      reconcile_hotplug() {
        local outputs_json has_sunshine enabled_others enabled_count
        outputs_json="$(get_outputs_json)"
        has_sunshine="$(jq -r --arg name "$output_name" '[ .[] | select(.name == $name) ] | length' <<< "$outputs_json")"
        enabled_others="$(jq -r --arg name "$output_name" '[ .[] | select(.name != $name and .enabled == true) ] | length' <<< "$outputs_json")"
        enabled_count="$(jq -r '[ .[] | select(.enabled == true) ] | length' <<< "$outputs_json")"

        if [ "$enabled_others" -gt 0 ] && [ "$has_sunshine" -gt 0 ]; then
          # Physical display connected/enabled: automatically tear down virtual display.
          destroy_virtual_output
          normalize_enabled_positions
        elif [ "$enabled_count" -eq 0 ]; then
          # Last physical display unplugged/powered off: debounce briefly, then spawn 2560x1440 virtual fallback.
          sleep 0.5
          outputs_json="$(get_outputs_json)"
          enabled_count="$(jq -r '[ .[] | select(.enabled == true) ] | length' <<< "$outputs_json")"
          if [ "$enabled_count" -eq 0 ]; then
            ensure_virtual_output 60
          fi
        fi
      }

      case "$action" in
        start)
          ( flock 9; do_start ) 9>"$lock_file"
          ;;
        stop|restore)
          ( flock 9; do_stop ) 9>"$lock_file"
          ;;
        ensure-headless)
          ( flock 9; do_ensure_headless ) 9>"$lock_file"
          ;;
        reconcile)
          ( flock 9; reconcile_hotplug ) 9>"$lock_file"
          ;;
        watch)
          while IFS= read -r _; do
            ( flock 9; reconcile_hotplug ) 9>"$lock_file" || true
          done < <(umbriel subscribe outputs)
          ;;
        *)
          echo "Usage: sunshine-umbriel-display {start|stop|restore|ensure-headless|reconcile|watch}" >&2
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
  # headless boots (0 physical monitors), and automatically restore any disabled
  # physical display if Sunshine exits or crashes mid-stream.
  systemd.user.services.sunshine.serviceConfig = {
    ExecStartPre = "${sunshineUmbrielDisplay}/bin/sunshine-umbriel-display ensure-headless";
    ExecStopPost = "${sunshineUmbrielDisplay}/bin/sunshine-umbriel-display stop";
  };

  # Keep desktop single-monitor: stream physical displays directly when attached,
  # auto-spawn 2560x1440 SUNSHINE on unplug/headless, and auto-destroy it on replug.
  systemd.user.services.sunshine-umbriel-display-watch = {
    description = "Auto-reconcile Sunshine virtual display on Umbriel output hotplug";
    wantedBy = [ "umbriel-session.target" ];
    partOf = [ "umbriel-session.target" ];
    after = [ "umbriel.service" "graphical-session.target" ];
    serviceConfig = {
      ExecStart = "${sunshineUmbrielDisplay}/bin/sunshine-umbriel-display watch";
      Restart = "always";
      RestartSec = "2s";
    };
  };

  systemd.user.services.omni-control = {
    description = "omni-control Computer-Use daemon & reverse hub (Umbriel Wayland)";
    wantedBy = [ "umbriel-session.target" ];
    partOf = [ "umbriel-session.target" ];
    after = [ "umbriel.service" "graphical-session.target" ];
    path = [
      pkgs.coreutils
      "/run/current-system/sw"
    ];
    unitConfig = {
      ConditionPathExists = "%h/.config/omni-control/config.toml";
    };
    serviceConfig = {
      ExecStart = "%h/.local/bin/omni-control serve --config %h/.config/omni-control/config.toml";
      Restart = "on-failure";
      RestartSec = 3;
      TimeoutStopSec = 5;
      NoNewPrivileges = true;
      UMask = "0077";
      LockPersonality = true;
      RestrictNamespaces = true;
      RestrictRealtime = true;
      RestrictSUIDSGID = true;
      SystemCallArchitectures = "native";
    };
  };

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
    allowedTCPPorts = [ 3773 18900 18901 47984 47989 48010 ];
    allowedUDPPorts = [ 47998 47999 48000 48002 48010 ];
  };
  networking.firewall.interfaces.tailscale0 = {
    allowedTCPPorts = [ 18900 18901 ];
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
    extraGroups = [ "networkmanager" "wheel" "uinput" "input" ];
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
