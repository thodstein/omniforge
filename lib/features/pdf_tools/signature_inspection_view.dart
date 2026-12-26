import 'package:material_ui/material_ui.dart';

import '../../core/crypto/cms_inspector.dart';
import '../../core/l10n/app_localizations.dart';

/// Форматирует дату сертификата в локальном виде ДД.ММ.ГГГГ ЧЧ:ММ.
String formatCertificateDate(DateTime? value) {
  if (value == null) return '—';
  final local = value.toLocal();
  String two(int n) => n.toString().padLeft(2, '0');
  return '${two(local.day)}.${two(local.month)}.${local.year} '
      '${two(local.hour)}:${two(local.minute)}';
}

/// Группирует hex-отпечаток для читаемости: пары байт через пробел.
String formatHexFingerprint(String? hex) {
  final value = (hex ?? '').replaceAll(RegExp(r'\s+'), '').toUpperCase();
  if (value.isEmpty) return '—';
  final buffer = StringBuffer();
  for (var i = 0; i < value.length; i += 2) {
    if (i > 0) buffer.write(' ');
    buffer.write(
      value.substring(i, i + 2 > value.length ? value.length : i + 2),
    );
  }
  return buffer.toString();
}

/// Карточка результата проверки CMS SignedData (открепленная/встроенная
/// подпись .sig/.p7s или встроенная подпись PDF).
class SignatureInspectionCard extends StatelessWidget {
  const SignatureInspectionCard({
    super.key,
    required this.inspection,
    this.error,
    this.fileName,
    this.index,
    this.onUseCertificate,
  });

  final CmsInspectionResult inspection;
  final String? error;
  final String? fileName;
  final int? index;
  final ValueChanged<CmsSignerResult>? onUseCertificate;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context;
    final valid = inspection.allValid;
    final title = index != null
        ? '${l10n.tr('pdf.signature.index', params: <String, String>{'index': '${index! + 1}'})}'
              '${fileName != null ? ' · $fileName' : ''}'
        : fileName ?? l10n.tr('pdf.signature.selected');
    final accent = valid ? theme.colorScheme.primary : theme.colorScheme.error;
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Container(
            color: valid
                ? theme.colorScheme.primaryContainer
                : theme.colorScheme.errorContainer,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            child: Row(
              children: <Widget>[
                Icon(
                  valid ? Icons.verified_outlined : Icons.gpp_bad_outlined,
                  color: valid
                      ? theme.colorScheme.onPrimaryContainer
                      : theme.colorScheme.onErrorContainer,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        title,
                        style: theme.textTheme.titleSmall?.copyWith(
                          color: valid
                              ? theme.colorScheme.onPrimaryContainer
                              : theme.colorScheme.onErrorContainer,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        l10n.tr(
                          valid
                              ? 'pdf.signature.valid'
                              : 'pdf.signature.invalid',
                        ),
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: valid
                              ? theme.colorScheme.onPrimaryContainer
                              : theme.colorScheme.onErrorContainer,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: <Widget>[
                    Chip(
                      visualDensity: VisualDensity.compact,
                      avatar: Icon(
                        inspection.detached
                            ? Icons.link_off
                            : Icons.attach_file,
                        size: 16,
                      ),
                      label: Text(
                        l10n.tr(
                          inspection.detached
                              ? 'pdf.signature.detached'
                              : 'pdf.signature.attached',
                        ),
                      ),
                    ),
                    Chip(
                      visualDensity: VisualDensity.compact,
                      avatar: const Icon(Icons.draw_outlined, size: 16),
                      label: Text('${inspection.signers.length}'),
                    ),
                    Chip(
                      visualDensity: VisualDensity.compact,
                      avatar: const Icon(Icons.badge_outlined, size: 16),
                      label: Text('${inspection.certificateCount}'),
                    ),
                  ],
                ),
                if (error != null) ...<Widget>[
                  const SizedBox(height: 10),
                  Text(
                    error!,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.error,
                    ),
                  ),
                ],
                if (inspection.signers.isNotEmpty) ...<Widget>[
                  const SizedBox(height: 12),
                  Text(
                    l10n.tr('pdf.signature.signers'),
                    style: theme.textTheme.titleSmall,
                  ),
                  const SizedBox(height: 6),
                  for (final signer in inspection.signers)
                    _SignerBlock(
                      signer: signer,
                      accent: accent,
                      onUseCertificate: onUseCertificate,
                    ),
                ],
                if (inspection.certificates.isNotEmpty) ...<Widget>[
                  const SizedBox(height: 8),
                  ExpansionTile(
                    tilePadding: EdgeInsets.zero,
                    childrenPadding: EdgeInsets.zero,
                    title: Text(
                      '${l10n.tr('pdf.signature.certificates')} '
                      '(${inspection.certificates.length})',
                      style: theme.textTheme.titleSmall,
                    ),
                    children: <Widget>[
                      for (var i = 0; i < inspection.certificates.length; i++)
                        _CertificateBlock(
                          certificate: inspection.certificates[i],
                          index: i,
                        ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _SignerBlock extends StatelessWidget {
  const _SignerBlock({
    required this.signer,
    required this.accent,
    this.onUseCertificate,
  });

  final CmsSignerResult signer;
  final Color accent;
  final ValueChanged<CmsSignerResult>? onUseCertificate;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context;
    final statusKey = 'pdf.signature.status.${signer.status}';
    final translated = l10n.tr(statusKey);
    final statusLabel = translated == statusKey ? signer.status : translated;
    final statusColor = signer.status == 'valid'
        ? theme.colorScheme.primary
        : signer.status == 'invalid'
        ? theme.colorScheme.error
        : theme.colorScheme.onSurfaceVariant;
    final fullName = signer.commonName?.trim();
    final org = signer.organization?.trim();
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        border: Border.all(color: theme.colorScheme.outlineVariant),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Wrap(
            spacing: 8,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: <Widget>[
              Text(
                fullName == null || fullName.isEmpty ? '—' : fullName,
                style: theme.textTheme.titleSmall,
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: statusColor.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(
                  statusLabel,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: statusColor,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          if (org != null && org.isNotEmpty) ...<Widget>[
            const SizedBox(height: 2),
            Text(org, style: theme.textTheme.bodySmall),
          ],
          const SizedBox(height: 6),
          if ((signer.inn ?? '').isNotEmpty)
            _MetaLine(label: 'ИНН', value: signer.inn!),
          if ((signer.snils ?? '').isNotEmpty)
            _MetaLine(label: 'СНИЛС', value: signer.snils!),
          if ((signer.ogrn ?? '').isNotEmpty)
            _MetaLine(label: 'ОГРН', value: signer.ogrn!),
          if ((signer.email ?? '').isNotEmpty)
            _MetaLine(label: 'E-mail', value: signer.email!),
          if (signer.digestAlgorithm.isNotEmpty ||
              signer.signatureAlgorithm.isNotEmpty)
            _MetaLine(
              label: l10n.tr('pdf.signature.alg'),
              value: <String>[
                if (signer.digestAlgorithm.isNotEmpty) signer.digestAlgorithm,
                if (signer.signatureAlgorithm.isNotEmpty)
                  signer.signatureAlgorithm,
              ].join(' / '),
            ),
          if (signer.notBefore != null || signer.notAfter != null)
            _MetaLine(
              label: l10n.tr('pdf.signature.validity'),
              value:
                  '${formatCertificateDate(signer.notBefore)} — '
                  '${formatCertificateDate(signer.notAfter)}',
            ),
          if ((signer.error ?? '').isNotEmpty) ...<Widget>[
            const SizedBox(height: 4),
            Text(
              signer.error!,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.error,
              ),
            ),
          ],
          if (signer.status == 'valid' && onUseCertificate != null) ...<Widget>[
            const SizedBox(height: 8),
            OutlinedButton.icon(
              key: ValueKey<String>('use-cert-stamp-${signer.index}'),
              onPressed: () => onUseCertificate!(signer),
              icon: const Icon(Icons.approval_outlined),
              label: Text(l10n.tr('pdf.signature.useStamp')),
            ),
          ],
        ],
      ),
    );
  }
}

class _CertificateBlock extends StatelessWidget {
  const _CertificateBlock({required this.certificate, required this.index});

  final CmsCertificate certificate;
  final int index;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context;
    final cn = certificate.commonName ?? '—';
    final org = certificate.organization ?? '';
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            '$cn${org.isNotEmpty ? ' · $org' : ''}',
            style: theme.textTheme.titleSmall,
          ),
          const SizedBox(height: 6),
          _MetaLine(label: l10n.tr('pdf.signature.subject'), value: cn),
          if (org.isNotEmpty)
            _MetaLine(label: l10n.tr('pdf.signature.issuer'), value: org),
          if ((certificate.inn ?? '').isNotEmpty)
            _MetaLine(label: 'ИНН', value: certificate.inn!),
          if ((certificate.ogrn ?? '').isNotEmpty)
            _MetaLine(label: 'ОГРН', value: certificate.ogrn!),
          if ((certificate.snils ?? '').isNotEmpty)
            _MetaLine(label: 'СНИЛС', value: certificate.snils!),
          if ((certificate.email ?? '').isNotEmpty)
            _MetaLine(label: 'E-mail', value: certificate.email!),
          _MetaLine(
            label: l10n.tr('pdf.signature.serial'),
            value: certificate.serialHex,
          ),
          _MetaLine(
            label: l10n.tr('pdf.signature.validity'),
            value:
                '${formatCertificateDate(certificate.notBefore)} — '
                '${formatCertificateDate(certificate.notAfter)}',
          ),
          _MetaLine(label: 'Ключ', value: certificate.publicKeyDescription),
          _MetaLine(
            label: l10n.tr('pdf.signature.thumbprint'),
            value: formatHexFingerprint(certificate.sha256Thumbprint),
            monospace: true,
          ),
        ],
      ),
    );
  }
}

class _MetaLine extends StatelessWidget {
  const _MetaLine({
    required this.label,
    required this.value,
    this.monospace = false,
  });

  final String label;
  final String value;
  final bool monospace;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 1.5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SizedBox(
            width: 150,
            child: Text(
              label,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          Expanded(
            child: SelectableText(
              value,
              style: theme.textTheme.bodySmall?.copyWith(
                fontFamily: monospace ? 'monospace' : null,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
