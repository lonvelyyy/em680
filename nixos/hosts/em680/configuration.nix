{ config, gatewayMihomo, pkgs, noctalia-plugins, ... }:

{
  imports = [ 
    ./hardware-configuration.nix
    ../../gateways.nix
    ../../modules/dual-gateway.nix
  ];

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

  networking.firewall.checkReversePath = "loose";

  programs.clash-verge = {
    enable = true;
    serviceMode = true;
    tunMode = true;
    autoStart = false;
    group = "wheel";
  };  

  services.sunshine = {
    enable = true;
    autoStart = true;
    capSysAdmin = true;
    openFirewall = false;
  };

  services.dualGateway = {
    enable = true;
    mihomoPackage = gatewayMihomo;
    nodeName = "em680";
    wanInterface = "wlp1s0";
  };

  networking.firewall.interfaces =
    let
      sunshineStreamingPorts = {
        allowedTCPPorts = [ 47984 47989 48010 ];
        allowedUDPPorts = [ 47998 47999 48000 48002 48010 ];
      };
    in
    {
      tailscale0 = sunshineStreamingPorts // {
        allowedTCPPorts = sunshineStreamingPorts.allowedTCPPorts ++ [ 47990 ];
      };
      wlp1s0 = sunshineStreamingPorts;
    };

  networking.firewall.allowedUDPPorts = [
    config.services.tailscale.port
  ];

  programs.niri.enable = true;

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

    # Override the launcher from the user Nix profile.
    xdg.dataFile."applications/chatgpt.desktop".text = ''
      [Desktop Entry]
      Name=ChatGPT
      Comment=ChatGPT by OpenAI
      GenericName=AI assistant
      Exec=chatgpt --ozone-platform=wayland --enable-wayland-ime --wayland-text-input-version=3 %U
      Icon=chatgpt
      Type=Application
      StartupNotify=true
      Categories=Utility;Development;
      MimeType=x-scheme-handler/codex;x-scheme-handler/http;x-scheme-handler/https;text/csv;application/vnd.openxmlformats-officedocument.wordprocessingml.document;application/vnd.openxmlformats-officedocument.presentationml.presentation;text/tab-separated-values;application/vnd.ms-excel;application/vnd.ms-excel.sheet.macroEnabled.12;application/vnd.openxmlformats-officedocument.spreadsheetml.sheet;
    '';
  };

  services.greetd = {
    enable = true;

    settings = {
      initial_session = {
        command = "${config.programs.niri.package}/bin/niri-session";
        user = "lonvelyyy";
      };
      default_session = {
        command = "${pkgs.tuigreet}/bin/tuigreet --time --cmd ${config.programs.niri.package}/bin/niri-session";
        user = "greeter";
      };
    };
  };

  systemd.user.services.niri.enableDefaultPath = false;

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
