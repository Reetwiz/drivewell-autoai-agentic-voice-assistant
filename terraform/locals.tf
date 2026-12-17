data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}
data "aws_region" "current" {}

locals {
  prefix     = "${var.owner}-DriveWell" # Assignment rule: every resource name uses <name>-DriveWell
  prefix_lc  = lower(local.prefix)      # ECR repository names must be lowercase
  account_id = data.aws_caller_identity.current.account_id
  partition  = data.aws_partition.current.partition
  region     = data.aws_region.current.region

  # AgentCore Runtime names allow only [a-zA-Z][a-zA-Z0-9_]{0,47} (no hyphens).
  runtime_name = "${var.owner}_DriveWell_autoai"

  repo_root = abspath("${path.module}/..")

  # Content hashes trigger image rebuilds and Lambda/runtime updates only when source changes.
  agent_src_hash = substr(sha1(join("", [
    for f in sort(concat(tolist(fileset("${local.repo_root}/agent", "app/*.py")), ["Dockerfile", "requirements.txt"])) :
    filesha1("${local.repo_root}/agent/${f}")
  ])), 0, 12)
  embedding_src_hash = substr(sha1(join("", [
    for f in sort(concat(tolist(fileset("${local.repo_root}/embedding", "kb/*.md")), ["Dockerfile", "requirements.txt", "handler.py"])) :
    filesha1("${local.repo_root}/embedding/${f}")
  ])), 0, 12)

}
