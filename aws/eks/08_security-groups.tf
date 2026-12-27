# Dedicated control plane, node and pod security groups.
# Nothing references them yet: the cluster, ENIConfig, launch template and Karpenter are unchanged.
locals {
  security_groups = {
    control_plane = "${var.eks.name}-control-plane-sg"
    node          = "${var.eks.name}-node-sg"
    pod           = "${var.eks.name}-pod-sg"
  }

  # Ports the control plane calls on pods (admission webhooks and aggregated API servers).
  control_plane_to_pod_ports = [15017, 9443, 10250, 10251, 5443, 10443, 9705]

  # key => { sg = owner, peer = source, protocol, from, to }
  ingress_rules = merge(
    {
      cp_https_from_node = { sg = "control_plane", peer = "node", protocol = "tcp", from = 443, to = 443 }
      cp_https_from_pod  = { sg = "control_plane", peer = "pod", protocol = "tcp", from = 443, to = 443 }

      node_kubelet_from_cp          = { sg = "node", peer = "control_plane", protocol = "tcp", from = 10250, to = 10250 }
      node_kubelet_from_pod         = { sg = "node", peer = "pod", protocol = "tcp", from = 10250, to = 10250 }
      node_cilium_health_from_node  = { sg = "node", peer = "node", protocol = "tcp", from = 4240, to = 4240 }
      node_icmp_echo_from_node      = { sg = "node", peer = "node", protocol = "icmp", from = 8, to = 0 }
      node_hubble_peer_from_pod     = { sg = "node", peer = "pod", protocol = "tcp", from = 4244, to = 4244 }
      node_vpc_cni_metrics_from_pod = { sg = "node", peer = "pod", protocol = "tcp", from = 61678, to = 61678 }
      node_network_policy_from_pod  = { sg = "node", peer = "pod", protocol = "tcp", from = 8162, to = 8162 }
      node_cilium_metrics_from_pod  = { sg = "node", peer = "pod", protocol = "tcp", from = 9962, to = 9964 }
      pod_dns_tcp_from_node         = { sg = "pod", peer = "node", protocol = "tcp", from = 53, to = 53 }
      pod_dns_udp_from_node         = { sg = "pod", peer = "node", protocol = "udp", from = 53, to = 53 }
      pod_dns_tcp_from_pod          = { sg = "pod", peer = "pod", protocol = "tcp", from = 53, to = 53 }
      pod_dns_udp_from_pod          = { sg = "pod", peer = "pod", protocol = "udp", from = 53, to = 53 }
      pod_unprivileged_tcp_from_pod = { sg = "pod", peer = "pod", protocol = "tcp", from = 1024, to = 65535 }
      pod_cilium_health_from_node   = { sg = "pod", peer = "node", protocol = "tcp", from = 4240, to = 4240 }
      pod_icmp_echo_from_node       = { sg = "pod", peer = "node", protocol = "icmp", from = 8, to = 0 }
    },
    # Kept as separate rules even above 1024, because the source is the control plane.
    {
      for port in local.control_plane_to_pod_ports :
      "pod_${port}_from_cp" => { sg = "pod", peer = "control_plane", protocol = "tcp", from = port, to = port }
    }
  )

  control_plane_egress_rules = merge(
    { kubelet_to_node = { peer = "node", port = 10250 } },
    { for port in local.control_plane_to_pod_ports : "${port}_to_pod" => { peer = "pod", port = port } }
  )
}

resource "aws_security_group" "main" {
  for_each = local.security_groups

  name        = each.value
  description = "EKS ${var.eks.name} ${replace(each.key, "_", " ")} security group"
  vpc_id      = var.vpc.id

  tags = merge(
    { Name = each.value },
    each.key == "node" ? { "kubernetes.io/cluster/${var.eks.name}" = "owned" } : {}
  )
}

resource "aws_vpc_security_group_ingress_rule" "main" {
  for_each = local.ingress_rules

  security_group_id            = aws_security_group.main[each.value.sg].id
  referenced_security_group_id = aws_security_group.main[each.value.peer].id
  ip_protocol                  = each.value.protocol
  from_port                    = each.value.from
  to_port                      = each.value.to
  description                  = each.key

  tags = { Name = each.key }
}

resource "aws_vpc_security_group_egress_rule" "control_plane" {
  for_each = local.control_plane_egress_rules

  security_group_id            = aws_security_group.main["control_plane"].id
  referenced_security_group_id = aws_security_group.main[each.value.peer].id
  ip_protocol                  = "tcp"
  from_port                    = each.value.port
  to_port                      = each.value.port
  description                  = "cp_${each.key}"

  tags = { Name = "cp_${each.key}" }
}

resource "aws_vpc_security_group_egress_rule" "all" {
  for_each = toset(["node", "pod"])

  security_group_id = aws_security_group.main[each.key].id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "-1"
  description       = "${each.key}_all_egress"

  tags = { Name = "${each.key}_all_egress" }
}
