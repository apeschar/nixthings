{lib, options, ...}: {
  # Avoid EC2 metadata retries before networking is up. Hosts using an
  # instance role for KMS can explicitly set this to "false".
  config = lib.optionalAttrs (options ? sops.environment) {
    sops.environment.AWS_EC2_METADATA_DISABLED = lib.mkDefault "true";
  };
}
