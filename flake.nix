{
  description = "Pedro's maintained Nim compiler";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.05";

  outputs = { self, nixpkgs }: let
    system = "x86_64-linux";
    pkgs = nixpkgs.legacyPackages.${system};
  in {
    packages.${system}.default = pkgs.callPackage ./nix/package.nix {
      sourceRevision = self.rev or "";
    };
    checks.${system}.compiler = self.packages.${system}.default;
  };
}
