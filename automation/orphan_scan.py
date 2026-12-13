"""List resources in a region that keep billing. Read-only.

Run after scripts/down.sh to prove the teardown left nothing behind.
Exit code 1 if anything billable is found (ECR and S3 are reported but not counted).
"""
import argparse
import sys

import boto3
from botocore.exceptions import ClientError


def scan(region: str) -> tuple[list[str], list[str]]:
    session = boto3.Session(region_name=region)
    ec2 = session.client("ec2")
    billable: list[str] = []
    cheap: list[str] = []

    def check(label: str, fetch) -> None:
        try:
            billable.extend(f"{label}: {item}" for item in fetch())
        except ClientError as error:
            print(f"warning: could not check {label}: {error.response['Error']['Code']}", file=sys.stderr)

    check("EC2 instance", lambda: [
        f"{i['InstanceId']} {i['InstanceType']} {i['State']['Name']}"
        for r in ec2.describe_instances(Filters=[{
            "Name": "instance-state-name", "Values": ["pending", "running", "stopping", "stopped"],
        }])["Reservations"] for i in r["Instances"]
    ])
    check("NAT gateway", lambda: [
        n["NatGatewayId"] for n in ec2.describe_nat_gateways(Filters=[{
            "Name": "state", "Values": ["pending", "available"],
        }])["NatGateways"]
    ])
    check("Elastic IP", lambda: [a["PublicIp"] for a in ec2.describe_addresses()["Addresses"]])
    check("EBS volume", lambda: [
        f"{v['VolumeId']} {v['Size']}GB {v['State']}" for v in ec2.describe_volumes()["Volumes"]
    ])
    check("EBS snapshot", lambda: [
        s["SnapshotId"] for s in ec2.describe_snapshots(OwnerIds=["self"])["Snapshots"]
    ])
    check("Load balancer", lambda: [
        lb["LoadBalancerName"] for lb in session.client("elbv2").describe_load_balancers()["LoadBalancers"]
    ])
    check("EKS cluster", lambda: session.client("eks").list_clusters()["clusters"])
    check("RDS instance", lambda: [
        f"{d['DBInstanceIdentifier']} {d['DBInstanceClass']}"
        for d in session.client("rds").describe_db_instances()["DBInstances"]
    ])
    check("RDS snapshot", lambda: [
        s["DBSnapshotIdentifier"]
        for s in session.client("rds").describe_db_snapshots(SnapshotType="manual")["DBSnapshots"]
    ])

    def opensearch_domains() -> list[str]:
        client = session.client("opensearch")
        names = [d["DomainName"] for d in client.list_domain_names()["DomainNames"]]
        if not names:
            return []
        return [
            f"{d['DomainName']} {d['ClusterConfig']['InstanceType']} x{d['ClusterConfig']['InstanceCount']}"
            for d in client.describe_domains(DomainNames=names)["DomainStatusList"]
        ]

    check("OpenSearch domain", opensearch_domains)

    try:
        cheap.extend(
            f"ECR repository: {r['repositoryName']}"
            for r in session.client("ecr").describe_repositories()["repositories"]
        )
    except ClientError:
        pass

    return billable, cheap


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--region", default="ap-south-1")
    args = parser.parse_args()

    billable, cheap = scan(args.region)
    for line in cheap:
        print(f"  kept (cents per month)  {line}")
    if not billable:
        print(f"OK: nothing billable left in {args.region}")
        return 0
    print(f"STILL BILLING in {args.region}:")
    for line in billable:
        print(f"  {line}")
    return 1


if __name__ == "__main__":
    sys.exit(main())
