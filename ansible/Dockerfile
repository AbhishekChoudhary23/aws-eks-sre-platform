# Ansible control node. Ansible does not run on native Windows, so it runs from this image.
FROM python:3.12-slim

RUN apt-get update \
 && apt-get install -y --no-install-recommends curl ca-certificates \
 && curl -fsSL -o /tmp/smp.deb https://s3.amazonaws.com/session-manager-downloads/plugin/latest/ubuntu_64bit/session-manager-plugin.deb \
 && dpkg -i /tmp/smp.deb \
 && rm -rf /tmp/smp.deb /var/lib/apt/lists/*

RUN pip install --no-cache-dir ansible-core boto3 botocore \
 && ansible-galaxy collection install amazon.aws community.aws

WORKDIR /ansible
ENTRYPOINT ["ansible-playbook"]
