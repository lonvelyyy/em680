{
  services.dualGateway = {
    targets = [
      { name = "k80pro"; port = 18580; }
      { name = "um750l"; port = 18581; }
      { name = "em680"; port = 18582; }
    ];

    lanSubnets = [ "10.42.0.0/24" "10.216.231.0/24" ];
  };
}
