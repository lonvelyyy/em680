{ config, lib, pkgs, ... }:

let
  cfg = config.services.dualGateway;
  tailscaleInterface = "tailscale0";
  hasHotspot = cfg.hotspotInterface != null || cfg.hotspotConnection != null || cfg.hotspotSubnet != null;
  selectors = map (target: target.name) cfg.targets;
  excluded = lib.unique (cfg.lanSubnets ++ [ "100.64.0.0/10" "fd7a:115c:a1e0::/48" ]);
  dnsServers = [
    "https://223.5.5.5/dns-query"
    "https://223.6.6.6/dns-query"
  ];
  controlDomains = [ "+.tailscale.com" "+.tailscale.io" "+.ts.net" ];

  # The same target generates the same profile on every host.
  clashProfile = target: (pkgs.formats.yaml { }).generate "Tailscale-${target.name}.yaml" {
    mode = "rule";
    ipv6 = true;
    tun = {
      enable = true;
      stack = "mips";
      auto-route = true;
      auto-detect-interface = true;
      dns-hijack = [ "any:53" ];
      exclude-interface = [ tailscaleInterface ];
      route-exclude-address = excluded;
    };
    dns = {
      enable = true;
      ipv6 = true;
      listen = "127.0.0.1:1053";
      enhanced-mode = "fake-ip";
      fake-ip-range = "198.18.0.1/16";
      fake-ip-filter = [ "*.local" "*.lan" ] ++ controlDomains;
      default-nameserver = dnsServers;
      nameserver-policy = lib.genAttrs controlDomains (_: map (server: "${server}#DIRECT") dnsServers);
      nameserver = map (server: "${server}#${target.name}") dnsServers;
    };
    proxies = [{
      inherit (target) name port;
      type = "socks5";
      server = "127.0.0.1";
      udp = true;
    }];
    rules = map (cidr:
      let kind = if lib.hasInfix ":" cidr then "IP-CIDR6" else "IP-CIDR";
      in "${kind},${cidr},DIRECT,no-resolve"
    ) excluded ++ [ "MATCH,${target.name}" ];
  };

  exitService = target:
    let
      name = lib.toLower target.name;
      unit = "dual-gateway-exit-${name}";
      # Honor the uppercase keys used by the original shared profile.
      exitAddress = ''.[$name] // .[($name | ascii_upcase)]'';
      physicalDns = map (server: "${server}#${cfg.wanInterface}") dnsServers;
      backend = pkgs.writeText "${unit}.json" (builtins.toJSON {
        mode = "rule";
        log-level = "info";
        mixed-port = target.port;
        bind-address = "127.0.0.1";
        allow-lan = false;
        interface-name = cfg.wanInterface;
        dns = {
          enable = true;
          enhanced-mode = "redir-host";
          nameserver = physicalDns;
          proxy-server-nameserver = physicalDns;
        };
        proxies = [{
          name = target.name;
          type = "tailscale";
          hostname = "${lib.toLower cfg.nodeName}-exit-${name}";
          state-dir = "/var/lib/${unit}/tsnet";
          accept-routes = false;
          exit-node-allow-lan-access = true;
          interface-name = cfg.wanInterface;
          udp = true;
        }];
        rules = [ "MATCH,${target.name}" ];
      });
      authInput = if cfg.authKeyFile == null then "--arg key ''"
        else ''--rawfile key "$CREDENTIALS_DIRECTORY/tailscale-auth-key"'';
    in lib.nameValuePair unit {
      description = "Mihomo Tailscale exit for ${target.name}";
      wantedBy = [ "multi-user.target" ];
      wants = [ "network-online.target" ];
      after = [ "network-online.target" ];
      restartTriggers = [ backend ];
      unitConfig.ConditionPathExists = cfg.exitNodesFile;
      serviceConfig = {
        StateDirectory = unit;
        StateDirectoryMode = "0700";
        RuntimeDirectory = unit;
        RuntimeDirectoryMode = "0700";
        UMask = "0077";
        Restart = "on-failure";
        RestartSec = 8;
        UnsetEnvironment = [
          "HTTP_PROXY" "HTTPS_PROXY" "ALL_PROXY" "http_proxy" "https_proxy" "all_proxy"
        ];
        LoadCredential = lib.optional (cfg.authKeyFile != null)
          "tailscale-auth-key:${cfg.authKeyFile}";
        ExecCondition = pkgs.writeShellScript "${unit}-ready" ''
          exec ${lib.getExe pkgs.jq} -e --arg name ${lib.escapeShellArg target.name} \
            '(${exitAddress}) | type == "string" and length > 0' \
            ${lib.escapeShellArg cfg.exitNodesFile} >/dev/null
        '';
        ExecStartPre = pkgs.writeShellScript "${unit}-config" ''
          set -eu
          ${lib.getExe pkgs.jq} -e --arg name ${lib.escapeShellArg target.name} \
            --slurpfile endpoints ${lib.escapeShellArg cfg.exitNodesFile} ${authInput} '
              .proxies[0]["exit-node"] = ($endpoints[0] | (${exitAddress}) // error("missing exit node"))
              | ($key | gsub("[[:space:]]"; "")) as $auth
              | if $auth == "" then . else .proxies[0]["auth-key"] = $auth end
            ' ${backend} > "$RUNTIME_DIRECTORY/config.json"
        '';
        ExecStart = ''${lib.getExe cfg.mihomoPackage} -d "/var/lib/${unit}" -f "/run/${unit}/config.json"'';
      };
    };

  hotspotDispatcher = pkgs.writeShellScript "dual-gateway-hotspot-forwarding" ''
    set -eu
    [ "$1" = ${lib.escapeShellArg cfg.hotspotInterface} ] || exit 0
    [ "''${CONNECTION_ID:-}" = ${lib.escapeShellArg cfg.hotspotConnection} ] || exit 0
    case "$2" in
      up|dhcp4-change|reapply) ;;
      *) exit 0 ;;
    esac

    nft=${pkgs.nftables}/bin/nft
    chain=nm-shared-${cfg.hotspotInterface}
    rules=$("$nft" list chain ip "$chain" filter_forward)
    if printf '%s\n' "$rules" | ${pkgs.gnugrep}/bin/grep -Fq 'comment "dual-gateway-tailnet-hotspot"'; then
      exit 0
    fi
    "$nft" insert rule ip "$chain" filter_forward \
      iifname '"${tailscaleInterface}"' oifname '"${cfg.hotspotInterface}"' \
      ip daddr ${lib.escapeShellArg cfg.hotspotSubnet} ct state new counter accept \
      comment '"dual-gateway-tailnet-hotspot"'
  '';
in
{
  options.services.dualGateway = {
    enable = lib.mkEnableOption "the shared Tailscale hotspot gateway";
    mihomoPackage = lib.mkPackageOption pkgs "mihomo" { };
    nodeName = lib.mkOption {
      type = lib.types.strMatching "[A-Za-z0-9-]+";
      description = "This host's name in the shared gateway list.";
    };
    wanInterface = lib.mkOption {
      type = lib.types.strMatching "[A-Za-z0-9_.-]+";
      description = "Physical interface used for Tailscale outbound transport and DNS.";
    };
    hotspotInterface = lib.mkOption {
      type = lib.types.nullOr (lib.types.strMatching "[A-Za-z0-9_.-]+");
      default = null;
      description = "NetworkManager hotspot interface, when this host provides a hotspot.";
    };
    hotspotConnection = lib.mkOption {
      type = lib.types.nullOr lib.types.nonEmptyStr;
      default = null;
      description = "Name of the NetworkManager hotspot connection using IPv4 shared mode.";
    };
    hotspotSubnet = lib.mkOption {
      type = lib.types.nullOr (lib.types.strMatching "[0-9.]+/[0-9]+");
      default = null;
      description = "IPv4 subnet advertised for this host's hotspot.";
    };
    lanSubnets = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      description = "Shared list of hotspot subnets that bypass Clash TUN.";
    };
    targets = lib.mkOption {
      type = lib.types.listOf (lib.types.submodule {
        options = {
          name = lib.mkOption { type = lib.types.strMatching "[A-Za-z0-9-]+"; };
          port = lib.mkOption { type = lib.types.port; };
        };
      });
      description = "Gateways and their shared loopback ports, including this host.";
    };
    exitNodesFile = lib.mkOption {
      type = lib.types.str;
      default = "/var/lib/dual-gateway/exits.json";
      description = "Private runtime JSON mapping gateway names to native Tailscale exit-node addresses.";
    };
    authKeyFile = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Optional private runtime Tailscale auth key for registering Mihomo identities.";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = builtins.elem (lib.toLower cfg.nodeName) (map lib.toLower selectors);
        message = "The local node must appear in the shared dual-gateway list.";
      }
      {
        assertion = builtins.length selectors == builtins.length (lib.unique (map lib.toLower selectors));
        message = "Dual-gateway names must be unique, ignoring case.";
      }
      {
        assertion = builtins.length cfg.targets == builtins.length (lib.unique (map (target: target.port) cfg.targets));
        message = "Dual-gateway loopback ports must be unique.";
      }
      {
        assertion = !hasHotspot || (
          cfg.hotspotInterface != null && cfg.hotspotConnection != null
          && builtins.elem cfg.hotspotSubnet cfg.lanSubnets
          && cfg.wanInterface != cfg.hotspotInterface
        );
        message = "Set all hotspot options together, with separate WAN and hotspot interfaces and a subnet from the shared list.";
      }
      {
        assertion = lib.hasPrefix "/" cfg.exitNodesFile
          && (cfg.authKeyFile == null || lib.hasPrefix "/" cfg.authKeyFile);
        message = "Dual-gateway runtime files must have absolute paths.";
      }
    ];

    services.tailscale = {
      interfaceName = tailscaleInterface;
      enable = true;
      useRoutingFeatures = "both";
      extraSetFlags = [ "--advertise-exit-node" "--accept-routes=true" ]
        ++ lib.optional (cfg.hotspotSubnet != null) "--advertise-routes=${cfg.hotspotSubnet}";
    };
    environment.etc = builtins.listToAttrs (map (target:
      lib.nameValuePair "dual-gateway/Tailscale-${target.name}.yaml" {
        source = clashProfile target;
      }
    ) cfg.targets);
    networking.networkmanager = lib.mkIf (
      cfg.hotspotInterface != null && cfg.hotspotConnection != null && cfg.hotspotSubnet != null
    ) {
      settings.main.firewall-backend = "nftables";
      dispatcherScripts = [{ source = hotspotDispatcher; }];
    };
    systemd.services = builtins.listToAttrs (map exitService cfg.targets);
  };
}
