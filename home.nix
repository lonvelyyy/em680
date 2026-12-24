{ config, lib, pkgs, unstable, llm-agents, ... }:

let
  t3code = llm-agents.t3code.override {
    providerPackages = [ llm-agents.antigravity-cli ];
  };
  t3codeDesktop = pkgs.symlinkJoin {
    name = "t3code-desktop-${t3code.version}";
    paths = [ t3code.desktop ];
    nativeBuildInputs = [ pkgs.makeBinaryWrapper ];
    postBuild = ''
      wrapProgram "$out/bin/t3code-desktop" \
        --set-default NIXOS_OZONE_WL 1 \
        --set T3CODE_DESKTOP_LAUNCHER_PATH "$out/bin/t3code-desktop" \
        --add-flags "--ozone-platform-hint=auto --enable-wayland-ime --wayland-text-input-version=3"
    '';
  };
  vivaldiWrapped = pkgs.symlinkJoin {
    name = "vivaldi-${pkgs.vivaldi.version}";
    paths = [ pkgs.vivaldi ];
    nativeBuildInputs = [ pkgs.makeBinaryWrapper ];
    postBuild = ''
      wrapProgram "$out/bin/vivaldi" \
        --add-flags "--enable-features=AcceleratedVideoDecodeLinuxGL,AcceleratedVideoDecodeLinuxZeroCopyGL,VaapiIgnoreDriverChecks --ignore-gpu-blocklist"
    '';
  };
in
{
  home.username = "lonvelyyy";
  home.homeDirectory = "/home/lonvelyyy";

  home.stateVersion = "26.05";

  programs.noctalia.enable = true;
  programs.noctalia.systemd.enable = true;
  programs.noctalia.settings.shell.polkit_agent = true;
  programs.noctalia.settings.hooks.theme_mode_changed = ''
    PATH="${lib.makeBinPath [ pkgs.glib pkgs.dconf ]}" \
      ${lib.getExe pkgs.bash} ${config.programs.noctalia.package}/share/noctalia/assets/templates/gtk/apply.sh \
      --appearance-only "$NOCTALIA_THEME_MODE"
  '';
  programs.noctalia.settings.theme.templates = {
    enable_builtin_templates = true;
    builtin_ids = [ "umbriel" "luciole" ];
  };

  i18n.inputMethod = {
    enable = true;
    type = "fcitx5";

    fcitx5 = {
      waylandFrontend = true;

      addons = with pkgs; [
        fcitx5-rime
        fcitx5-gtk
      ];
      settings.inputMethod = {
        GroupOrder."0" = "Default";
        "Groups/0" = {
          Name = "Default";
          "Default Layout" = "us";
          DefaultIM = "rime";
        };
        "Groups/0/Items/0".Name = "keyboard-us";
        "Groups/0/Items/1".Name = "rime";
      };
    };
  };

  xdg.dataFile."fcitx5/rime/default.custom.yaml".text = ''
    patch:
      schema_list:
        - schema: double_pinyin
  '';
  xdg.dataFile."fcitx5/rime/double_pinyin.custom.yaml".text = ''
    patch:
      "switches/@2/reset": 1
  '';

  xdg.mimeApps = {
    enable = true;
    defaultApplications = {
      "text/html" = "vivaldi-stable.desktop";
      "x-scheme-handler/http" = "vivaldi-stable.desktop";
      "x-scheme-handler/https" = "vivaldi-stable.desktop";
      "inode/directory" = "dev.noctalia.luciole.desktop";
    };
  };

  xdg.configFile."umbriel/config.toml".source = ./home/umbriel/config.toml;

  # Ensure Sunshine uses wlr-screencopy under Umbriel, avoids Tailscale MTU 1280
  # IPv4 fragmentation / double encryption, and enforces AMD VAAPI single-frame VBV
  # to prevent oversized IDR frames from skipping FEC, while keeping sunshine.conf
  # writable for the Sunshine Web UI.
  home.activation.ensureSunshineWlrCapture = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    if [ -z "''${DRY_RUN:-}" ]; then
      sunshine_conf="$HOME/.config/sunshine/sunshine.conf"
      if [ ! -f "$sunshine_conf" ]; then
        ${pkgs.coreutils}/bin/mkdir -p "$HOME/.config/sunshine"
        : > "$sunshine_conf"
      elif [ -s "$sunshine_conf" ] && [ -n "$(${pkgs.coreutils}/bin/tail -c 1 "$sunshine_conf")" ]; then
        printf '\n' >> "$sunshine_conf"
      fi
      for entry in "capture=wlr" "packetsize=1184" "wan_encryption_mode=0" "lan_encryption_mode=0" "vaapi_strict_rc_buffer=enabled" "output_name=SUNSHINE"; do
        key="''${entry%%=*}"
        val="''${entry#*=}"
        if ! ${pkgs.gnugrep}/bin/grep -Eq "^[[:space:]]*$key[[:space:]]*=" "$sunshine_conf"; then
          printf '%s = %s\n' "$key" "$val" >> "$sunshine_conf"
        fi
      done
    fi
  '';

  programs.kitty = {
    enable = true;
    extraConfig = ''
      include themes/noctalia.conf
    '';
  };

  programs.luciole.enable = true;

  programs.obsidian = {
    enable = true;
  };

  home.packages = with pkgs; [
    vivaldiWrapped
    neovim
    yazi
    glib
    adw-gtk3
    unstable.qq
    unstable.wechat
    llm-agents.pi
    magpie
    llm-agents.antigravity-cli
    t3code
    t3codeDesktop
    (writeShellApplication {
      name = "umbriel-move-workspaces-next";
      runtimeInputs = [ jq ];
      text = ''
        if [ "$#" -eq 0 ]; then
          exit 0
        fi

        outputs_json="$(umbriel outputs --json)"
        mapfile -t enabled_outputs < <(
          jq -r '[.[] | select(.enabled == true) | .name] | .[]' <<< "$outputs_json"
        )

        count="''${#enabled_outputs[@]}"
        if [ "$count" -lt 2 ]; then
          exit 0
        fi

        workspaces_json="$(umbriel workspaces --json)"
        current_output="$(
          jq -r --arg name "$1" '([.[] | select(.name == $name) | .output][0]) // empty' <<< "$workspaces_json"
        )"

        if [ -z "$current_output" ]; then
          current_output="$(
            jq -r '([.[] | select(.focused == true) | .name][0]) // empty' <<< "$outputs_json"
          )"
        fi

        next_idx=0
        for i in "''${!enabled_outputs[@]}"; do
          if [ "''${enabled_outputs[$i]}" = "$current_output" ]; then
            next_idx=$(( (i + 1) % count ))
            break
          fi
        done
        target_output="''${enabled_outputs[$next_idx]}"

        for ws in "$@"; do
          ws_output="$(
            jq -r --arg name "$ws" '([.[] | select(.name == $name) | .output][0]) // empty' <<< "$workspaces_json"
          )"
          if [ -n "$ws_output" ] && [ "$ws_output" != "$target_output" ]; then
            umbriel msg workspace-move-to-output "$target_output" "$ws" >/dev/null
          fi
        done
      '';
    })
    (writeShellApplication {
      name = "umbriel-move-column-to-last-workspace";
      runtimeInputs = [ jq ];
      text = ''
        workspaces_json="$(umbriel workspaces --json)"

        focused_output="$(
          jq -r '([.[] | select(.focused == true) | .output][0]) // empty' <<< "$workspaces_json"
        )"
        if [ -z "$focused_output" ]; then
          exit 0
        fi

        IFS=$'\t' read -r target_named target_name target_index < <(
          jq -r --arg out "$focused_output" '
            ([.[] | select(.output == $out and .previous == true)][0]) as $ws
            | if $ws == null then empty else "\($ws.named)\t\($ws.name)\t\($ws.index)" end
          ' <<< "$workspaces_json"
        ) || exit 0

        if [ -z "''${target_named:-}" ]; then
          exit 0
        fi

        if [ "$target_named" = "true" ]; then
          umbriel msg column-move-to-workspace "$target_name" >/dev/null
        else
          umbriel msg column-move-to-workspace --index "$target_index" --output "$focused_output" >/dev/null
        fi
      '';
    })
    (writeShellApplication {
      name = "umbriel-toggle-scratchpad";
      runtimeInputs = [ jq ];
      text = ''
        pad="''${1:-0}"

        focused_win_json="$(umbriel focused-window --json 2>/dev/null)" || exit 0
        cur_pad="$(jq -r '.scratchpad // empty' <<< "$focused_win_json" 2>/dev/null || true)"

        if [ "$cur_pad" != "$pad" ]; then
          umbriel msg window-move-to-scratchpad "$pad" >/dev/null
          exit 0
        fi

        workspaces_json="$(umbriel workspaces --json)"
        mapfile -t ws < <(
          jq -r '
            ([.[] | select(.focused == true)][0]) as $ws
            | if $ws == null then empty else ($ws.named | tostring), ($ws.name // ""), ($ws.index | tostring), ($ws.output // "") end
          ' <<< "$workspaces_json"
        )
        if [ "''${#ws[@]}" -lt 4 ]; then
          exit 0
        fi

        target_named="''${ws[0]}"
        target_name="''${ws[1]}"
        target_index="''${ws[2]}"
        target_output="''${ws[3]}"

        if [ "$target_named" = "true" ]; then
          umbriel msg window-move-to-workspace "$target_name" >/dev/null
        else
          umbriel msg window-move-to-workspace --index "$target_index" --output "$target_output" >/dev/null
        fi
      '';
    })
    (writeShellApplication {
      name = "umbriel-equalize-column-heights";
      runtimeInputs = [ jq ];
      text = ''
        focused_json="$(umbriel focused-window --json 2>/dev/null)" || exit 0

        mapfile -t fields < <(
          jq -r '(.id // ""), (.column // -1), (.floating // false), (.workspace // ""), (.scratchpad // "")' <<< "$focused_json"
        )
        orig_id="''${fields[0]:-}"
        col="''${fields[1]:--1}"
        floating="''${fields[2]:-false}"
        ws="''${fields[3]:-}"
        sp="''${fields[4]:-}"

        if [ -z "''${orig_id:-}" ] || [ "$floating" = "true" ] || [ "$col" -lt 0 ]; then
          exit 0
        fi

        windows_json="$(umbriel windows --json)"
        mapfile -t unit_ids < <(
          jq -r --arg ws "$ws" --arg sp "$sp" --argjson col "$col" '
            [
              .[]
              | select(
                  (.workspace // "") == $ws
                  and (.scratchpad // "") == $sp
                  and (.floating // false) == false
                  and (.column // -1) == $col
                  and (.tab_hidden // false) == false
                  and ((.id // "") != "")
                )
            ]
            | sort_by(.row // 0)
            | .[].id
          ' <<< "$windows_json"
        )

        n="''${#unit_ids[@]}"
        if [ "$n" -eq 0 ]; then
          exit 0
        fi

        frac="$(jq -nr --argjson n "$n" '([1 / $n, 0.1] | max)')"
        passes=1
        if [ "$n" -ge 3 ]; then
          passes=3
        fi

        for ((p = 0; p < passes; p++)); do
          for wid in "''${unit_ids[@]}"; do
            umbriel msg window-focus "$wid" >/dev/null
            umbriel msg window-set-secondary-extent "$frac" >/dev/null
          done
        done

        umbriel msg window-focus "$orig_id" >/dev/null
      '';
    })
    (writeShellApplication {
      name = "sunshine-umbriel-display";
      runtimeInputs = [ jq coreutils ];
      text = ''
        action="''${1:-start}"
        output_name="SUNSHINE"

        export XDG_RUNTIME_DIR="''${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
        if [ -z "''${UMBRIEL_SOCKET:-}" ]; then
          for sock in "$XDG_RUNTIME_DIR"/umbriel-*.sock; do
            if [ -S "$sock" ]; then
              export UMBRIEL_SOCKET="$sock"
              break
            fi
          done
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
            fi
            ;;
          *)
            echo "Usage: sunshine-umbriel-display {start|stop|ensure-headless}" >&2
            exit 2
            ;;
        esac
      '';
    })
  ];
}
