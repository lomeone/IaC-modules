resource "aws_eks_cluster" "main" {
  name    = var.eks.name
  version = var.eks.version

  role_arn = aws_iam_role.eks.arn

  vpc_config {
    subnet_ids              = var.vpc.subnet_ids.control_plane
    endpoint_private_access = true
    endpoint_public_access  = true
  }

  kubernetes_network_config {
    service_ipv4_cidr = var.network.service_ipv4_cidr
  }

  access_config {
    authentication_mode = "API_AND_CONFIG_MAP"
  }

  tags = {
    "karpenter.sh/discovery" = "${var.eks.name}"
  }

  depends_on = [
    aws_iam_role_policy_attachment.eks_AmazonEKSClusterPolicy,
    aws_iam_role_policy_attachment.eks_AmazonEKSVPCResourceController
  ]
}

data "tls_certificate" "eks_tls" {
  url = aws_eks_cluster.main.identity[0].oidc[0].issuer
}

# Specifying both volumes keeps Bottlerocket's OS/data EBS layout explicit.
# No AMI, security group, user data or instance type here, so EKS keeps supplying them
# (cluster security group, node bootstrap settings including max-pods).
resource "aws_launch_template" "default_node_group" {
  name_prefix = "${aws_eks_cluster.main.name}-default-node-group-"

  # OS volume
  block_device_mappings {
    device_name = "/dev/xvda"

    ebs {
      volume_size           = 6
      volume_type           = "gp3"
      encrypted             = true
      delete_on_termination = true
    }
  }

  # Data volume (container images, logs, ephemeral storage)
  block_device_mappings {
    device_name = "/dev/xvdb"

    ebs {
      volume_size           = 20
      volume_type           = "gp3"
      encrypted             = true
      delete_on_termination = true
    }
  }

  # EKS defaults the hop limit to 2 for custom launch templates; keep the current value of 1.
  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }
}

# Latest Bottlerocket release for the cluster's Kubernetes version. A new release in SSM rolls the node group on the next apply.
data "aws_ssm_parameter" "bottlerocket_release_version" {
  name = "/aws/service/bottlerocket/aws-k8s-${aws_eks_cluster.main.version}/arm64/latest/image_version"
}

# Managed Bottlerocket node group. The _br suffix is temporary until it is renamed back to default_node_group.
resource "aws_eks_node_group" "default_node_group_br" {
  cluster_name    = aws_eks_cluster.main.name
  node_group_name = "default_node_group_br"
  node_role_arn   = aws_iam_role.node_group.arn
  subnet_ids      = [var.vpc.subnet_ids.node[0]]
  release_version = nonsensitive(data.aws_ssm_parameter.bottlerocket_release_version.value)

  launch_template {
    id      = aws_launch_template.default_node_group.id
    version = aws_launch_template.default_node_group.latest_version
  }

  scaling_config {
    desired_size = var.node_group.desired_size
    max_size     = var.node_group.max_size
    min_size     = var.node_group.min_size
  }

  depends_on = [
    aws_iam_role_policy_attachment.node_group_AmazonEKSWorkerNodePolicy,
    aws_iam_role_policy_attachment.node_group_AmazonEC2ContainerRegistryPullOnly,
    aws_iam_role_policy_attachment.node_group_AmazonEKS_CNI_Policy,
    aws_iam_role_policy_attachment.node_group_AmazonSSMManagedInstanceCore
  ]

  ami_type = "BOTTLEROCKET_ARM_64"

  instance_types = var.node_group.node_instance_type

  taint {
    key    = "node.cilium.io/agent-not-ready"
    value  = "true"
    effect = "NO_EXECUTE"
  }

  # Removed by istiod (taint.enabled) once istio-cni and ztunnel are Ready on the node.
  # CoreDNS, istiod and cilium-operator must tolerate it, otherwise a cold start deadlocks.
  taint {
    key    = "cni.istio.io/not-ready"
    value  = "true"
    effect = "NO_SCHEDULE"
  }
}

resource "null_resource" "add_karpenter_tag" {
  count = length(var.vpc.subnet_ids.node)

  provisioner "local-exec" {
    command = <<EOT
      aws ec2 create-tags --region ${var.region} --resources ${aws_eks_cluster.main.vpc_config[0].cluster_security_group_id} --tags Key=karpenter.sh/discovery,Value=${aws_eks_cluster.main.name}
    EOT
  }
}
