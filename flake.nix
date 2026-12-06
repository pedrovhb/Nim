{
  description = "Pedro's maintained Nim compiler";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.05";

  outputs = { self, nixpkgs }: let
    system = "x86_64-linux";
    pkgs = nixpkgs.legacyPackages.${system};
  in {
    packages.${system} = {
      default = pkgs.callPackage ./nix/package.nix {
        sourceRevision = self.rev or "";
      };
      nimble = pkgs.callPackage ./nix/nimble.nix {
        nim = self.packages.${system}.default;
      };
    };
    checks.${system} = {
      compiler = self.packages.${system}.default;
      inherit (self.packages.${system}) nimble;
    };
  };
}
