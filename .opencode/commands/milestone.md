---
description: Запустить или закрыть очередной этап ТЗ OmniForge (Этапы 1–7) по PROGRESS.md и AGENT_PLAYBOOK.md
subagent: false
---

Этап/задача: $ARGUMENTS

Если аргументы пусты — возьми первый незакрытый этап из `PROGRESS.md` (сверься с `SPEC.md` §7 и `AGENT_PLAYBOOK.md` §5).

1. Прочитай `AGENTS.md`, `PROGRESS.md`, `ARCHITECTURE.md`, `docs/AGENTS-MEMORY.md`, нужный раздел `SPEC.md` и чек-лист
   этапа в `AGENT_PLAYBOOK.md` §5; загрузи навыки этапа (`omniforge-project`, `omniforge-architecture`,
   `omniforge-quality` + доменные).
2. Проверь, что предыдущий этап закрыт (статус в `PROGRESS.md`, зелёные проверки). Если нет — сначала доведи предыдущий
   или явно сообщи пользователю о блокере.
3. Составь `todowrite`-план по пунктам этапа, определи непересекающиеся по файлам воркстримы и запусти субагентов
   (`researcher`, `architect`, `flutter-dev`, `native-dev`, `implementer`), затем `reviewer`/`security-reviewer`/
   `verifier`.
4. Реализуй все пункты этапа полностью (без заглушек и TODO), с тестами и русскими строками UI; соблюдай инварианты
   `AGENTS.md` (ноль Python, Offline-First, `.omniforge/temp/`, SHA-256, атомарный перенос).
5. Прогони полный набор проверок этапа:
   - `node scripts/of-guard.mjs all`;
   - `dart format lib test --output=none --set-exit-if-changed`;
   - `flutter analyze --no-pub`;
   - `flutter test --no-pub`;
   - при изменении обвязки — синтаксис плагинов и prettier;
   - целевые сборки (`flutter build windows --release`, `flutter build apk --debug --no-pub`) — если доступны, иначе
     BLOCKED с причиной.
6. Обнови `PROGRESS.md`: статус этапа, журнал (дата, что сделано, файлы, команды → результаты, ограничения), при
   необходимости `ARCHITECTURE.md` и память (`project_learn`).
7. Отчитайся по чек-листу этапа (PASS/FAIL/BLOCKED по каждому критерию) и запроси у пользователя подтверждение на
   переход к следующему этапу. Commit/push — только по явной просьбе или если это прямо следует из задачи.
