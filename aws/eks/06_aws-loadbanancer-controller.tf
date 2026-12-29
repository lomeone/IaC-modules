# The AWS Load Balancer Controller release is managed by Argo CD, and its IRSA
# role and policy by the root module that owns IAM. These blocks only drop the
# objects from this module's state; nothing is destroyed.
# Delete them once every workspace using this module has applied them.
removed {
  from = helm_release.aws_loadbalancer_controller

  lifecycle {
    destroy = false
  }
}

removed {
  from = aws_iam_role.aws_lb_controller

  lifecycle {
    destroy = false
  }
}

removed {
  from = aws_iam_policy.aws_lb_controller

  lifecycle {
    destroy = false
  }
}

removed {
  from = aws_iam_role_policy_attachment.aws_lb_controller_AmazonEKSLoadBalancerControllerPolicy

  lifecycle {
    destroy = false
  }
}
