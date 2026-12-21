{
  description = "My NixOS configuration";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";
    nixpkgs-unstable.url = "github:NixOS/nixpkgs/nixpkgs-unstable";

    home-manager = {
      url = "github:nix-community/home-manager/release-26.11";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    umbriel.url = "github:noctalia-dev/umbriel/cachix";
    luciole.url = "github:noctalia-dev/luciole/cachix";
    noctalia-greeter.url = "github:noctalia-dev/noctalia-greeter/cachix";
    noctalia.url = "github:noctalia-dev/noctalia/cachix";
    noctalia-plugins = {
      url = "github:noctalia-dev/official-plugins";
      flake = false;
    };
    magpie = {
      url = "github:yetone/magpie-releases";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    llm-agents.url = "github:numtide/llm-agents.nix";
  };

  outputs = inputs@{ nixpkgs, home-manager, noctalia, umbriel, luciole, noctalia-greeter, ... }: {
    nixosConfigurations = nixpkgs.lib.genAttrs [ "em680" ] (host: nixpkgs.lib.nixosSystem {
      specialArgs = {
        inherit (inputs) noctalia-plugins;
      };

      modules = [
        ./nixos/common.nix
        ./nixos/hosts/${host}/configuration.nix

        umbriel.nixosModules.default
        noctalia-greeter.nixosModules.default
        home-manager.nixosModules.home-manager

        {
          nixpkgs.overlays = [ inputs.magpie.overlays.default ];

          home-manager.useGlobalPkgs = true;
          home-manager.useUserPackages = true;

          home-manager.extraSpecialArgs = {
            unstable = import inputs.nixpkgs-unstable {
              system = "x86_64-linux";
              config.allowUnfree = true;
            };
            llm-agents = inputs.llm-agents.packages.x86_64-linux;
          };

          home-manager.sharedModules = [
            noctalia.homeModules.default
            luciole.homeModules.default
          ];

          home-manager.users.lonvelyyy = import ./home.nix;
        }
      ];
    });
  };
}
