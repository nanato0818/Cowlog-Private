"""Configure aggregate alarms without logging payloads or device tokens."""
import argparse
import boto3


def configure(stack, region):
    session = boto3.Session(region_name=region)
    logs = session.client('logs')
    cw = session.client('cloudwatch')
    cfn = session.client('cloudformation')
    for logical in ('ApiFunction', 'NoticeWorker'):
        name = cfn.describe_stack_resource(StackName=stack, LogicalResourceId=logical)[
            'StackResourceDetail']['PhysicalResourceId']
        logs.put_metric_filter(
            logGroupName='/aws/lambda/'+name, filterName='CowlogPushFailure',
            filterPattern='"CowlogPushFailure"',
            metricTransformations=[dict(metricName='PublishRejected',metricNamespace='Cowlog/'+stack,
                                        metricValue='1',defaultValue=0)])
    for kind in ('APNS','APNS_SANDBOX','GCM','PublishRejected'):
        metric = (dict(Namespace='Cowlog/'+stack,MetricName=kind)
                  if kind == 'PublishRejected' else
                  dict(Namespace='AWS/SNS',MetricName='NumberOfNotificationsFailed',
                       Dimensions=[dict(Name='Application',Value='Cowlog'),dict(Name='Platform',Value=kind)]))
        alarm = stack+'-PushFailure-'+kind
        # Preserve any actions separately configured by operators.
        prior = cw.describe_alarms(AlarmNames=[alarm])['MetricAlarms']
        actions = {k: prior[0][k] for k in ('ActionsEnabled','AlarmActions','OKActions','InsufficientDataActions')} if prior else {}
        cw.put_metric_alarm(AlarmName=alarm, Statistic='Sum',Period=60,EvaluationPeriods=5,
                            DatapointsToAlarm=1,Threshold=1,ComparisonOperator='GreaterThanOrEqualToThreshold',
                            TreatMissingData='notBreaching',**metric,**actions)
        print(alarm)


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--stack',required=True)
    parser.add_argument('--region',required=True)
    args = parser.parse_args()
    configure(args.stack,args.region)
