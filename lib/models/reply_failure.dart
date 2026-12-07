enum ReplyFailureKind {
  timeout,
  connection,
  authentication,
  balance,
  rateLimited,
  attachment,
  response,
  storage,
  scopeChanged,
  contextLimit,
  service,
  unknown,
}

/// Only a bounded category, timestamp and HTTP status are stored. Provider
/// bodies and exception strings may contain credentials or user content.
class ReplyFailure {
  ReplyFailure(this.kind, {DateTime? occurredAt, this.httpStatus})
    : occurredAt = occurredAt ?? DateTime.now();

  final ReplyFailureKind kind;
  final DateTime occurredAt;
  final int? httpStatus;

  bool get retryable => switch (kind) {
    ReplyFailureKind.authentication ||
    ReplyFailureKind.balance ||
    ReplyFailureKind.attachment => false,
    _ => true,
  };

  String get message => switch (kind) {
    ReplyFailureKind.timeout => '响应超时，请重试',
    ReplyFailureKind.connection => '连接中断，请重试',
    ReplyFailureKind.authentication => '验证失败，请检查 API Key',
    ReplyFailureKind.balance => '可用余额不足，请检查账户',
    ReplyFailureKind.rateLimited => '请求过于频繁，请稍后重试',
    ReplyFailureKind.attachment => '当前模型不支持这类附件',
    ReplyFailureKind.response => '未收到完整回复，请重试',
    ReplyFailureKind.scopeChanged => '设置或项目权限已变化，请重新发送',
    ReplyFailureKind.contextLimit => '本轮内容超出上限，请缩小引用范围或分次发送',
    ReplyFailureKind.storage => '无法保存本次回复，请重试',
    ReplyFailureKind.service => '服务暂不可用，请稍后重试',
    ReplyFailureKind.unknown => '生成失败，请重试',
  };

  factory ReplyFailure.fromJson(Map json) => ReplyFailure(
    ReplyFailureKind.values.firstWhere(
      (kind) => kind.name == json['kind'],
      orElse: () => ReplyFailureKind.unknown,
    ),
    occurredAt: DateTime.parse(json['at'] as String),
    httpStatus: json['httpStatus'] as int?,
  );

  Map<String, Object?> toJson() => {
    'kind': kind.name,
    'at': occurredAt.toUtc().toIso8601String(),
    if (httpStatus != null) 'httpStatus': httpStatus,
    'retryable': retryable,
  };
}
