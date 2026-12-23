{ config, lib, pkgs, noctalia-plugins, ... }:

{
  imports = [ ./hardware-configuration.nix ];

  boot.loader.systemd-boot.enable = true;
  boot.loader.efi.canTouchEfiVariables = true;

  networking.hostName = "em680";

  boot.kernelPackages = pkgs.linuxPackages_latest;

  # Use the unused DP-1 connector as a virtual display for streaming.
  boot.kernelParams = [
    "video=DP-1:e"
    "drm.edid_firmware=DP-1:edid/em680-sunshine-qhd.bin"
  ];
  boot.initrd.extraFirmwarePaths = [ "edid/em680-sunshine-qhd.bin" ];
  hardware.firmware = [
    (pkgs.runCommand "em680-sunshine-edid" { } ''
      mkdir -p "$out/lib/firmware/edid"
      # EDID 1.4 with a 2752x1548 preferred mode at 30 Hz (137.970 MHz, 2920x1575 total).
      ${pkgs.coreutils}/bin/base64 --decode > "$out/lib/firmware/edid/em680-sunshine-qhd.bin" <<'EDID'
      AP///////wBaVAEAAQAAAAEkAQSlPCJ4Bu6Ro1RMmSYPUFQAAAABAQEBAQEBAQEBAQEBAQEB5TXA
      qKAMG2AwIDUAVVAhAAAaAAAA/ABTdW5zaGluZSBRSEQKAAAAEAAAAAAAAAAAAAAAAAAAAAAAEAAA
      AAAAAAAAAAAAAAAAAOk=
      EDID
    '')
  ];

  hardware.bluetooth.enable = true;

  # Keep Intel Wi-Fi active while powered to avoid 20-30 ms streaming latency spikes.
  networking.networkmanager.wifi.powersave = false;
  boot.extraModprobeConfig = ''
    options iwlwifi power_save=0
    options iwlmvm power_scheme=1
  '';

  services.sunshine = {
    enable = true;
    autoStart = true;
    capSysAdmin = true;
    openFirewall = false;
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

    programs.mpv.enable = true;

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
