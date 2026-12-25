# Every CLI this project needs, pinned, so the only thing to install is Docker.
FROM hashicorp/terraform:1.17.3 AS terraform
FROM ghcr.io/terraform-linters/tflint:v0.66.0 AS tflint
FROM aquasec/trivy:0.77.0 AS trivy
FROM docker:29.10.2-cli AS docker

FROM python:3.13-slim
RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates curl git \
 && rm -rf /var/lib/apt/lists/*
# Lets Ansible reach EC2 through AWS Systems Manager instead of SSH (AWS mode only)
RUN curl -fsSLo /tmp/ssm.deb https://s3.amazonaws.com/session-manager-downloads/plugin/latest/ubuntu_64bit/session-manager-plugin.deb \
 && dpkg -i /tmp/ssm.deb && rm /tmp/ssm.deb
RUN pip install --no-cache-dir ansible==15.1.0 ansible-lint boto3 awscli

COPY --from=terraform /bin/terraform /usr/local/bin/
COPY --from=tflint /usr/local/bin/tflint /usr/local/bin/
COPY --from=trivy /usr/local/bin/trivy /usr/local/bin/
COPY --from=docker /usr/local/bin/docker /usr/local/bin/

# World-writable because the container runs as the calling user, not root
RUN mkdir -p /cache/plugins && chmod -R 0777 /cache
ENV HOME=/cache \
    TF_PLUGIN_CACHE_DIR=/cache/plugins \
    TRIVY_CACHE_DIR=/cache/trivy \
    ANSIBLE_CONFIG=/work/ansible/ansible.cfg
WORKDIR /work
USER 1000
