# Окружения и развёртывание веб-стенда

Два независимых способа развернуть одну страницу Nginx. В Kubernetes количеством
реплик управляет Helm. В OpenStack на каждое окружение приходится одна VM.
Контейнеры мониторинга запускаются [отдельно через Compose](README.md).

| Окружение | Настройки | Kubernetes | Argo CD |
|---|---|---|---|
| dev | [values-dev.yaml](../values-dev.yaml) | 1 Pod, без PDB | автоматическая синхронизация, self-heal и prune |
| stage | [values-stage.yaml](../values-stage.yaml) | 2 Pod, minAvailable 1 | ручная синхронизация проверенного SHA |

## GitOps с Argo CD

Для отдельного тестового кластера с Argo CD в namespace `argocd`.
Приложения используют проект `default`, публичный репозиторий и основную ветку
`codex/devops-portfolio`. Перед применением в собственном кластере заменить
`repoURL` на доверенный форк в обоих файлах, проверить ветку и права проекта.
В dev контроллер будет применять будущие изменения и удалять ресурсы, исключённые
из Git. Имена `ggvpn-dev` и `ggvpn-stage` должны быть свободны.
В общем кластере ограничить репозиторий и namespace через выделенный AppProject.

```bash
export KUBE_CONTEXT=your-test-context
kubectl --context "$KUBE_CONTEXT" apply -f ops/gitops/dev.yaml
kubectl --context "$KUBE_CONTEXT" apply -f ops/gitops/stage.yaml
kubectl --context "$KUBE_CONTEXT" -n argocd get applications
```

После входа в CLI именно этого Argo CD дождаться dev, зафиксировать проверенный
коммит и убедиться, что он совпал с версией из CI. При изменениях манифестов
самих Application снова применить их через kubectl.

```bash
argocd app wait ggvpn-dev --sync --health --timeout 180
sha=$(kubectl --context "$KUBE_CONTEXT" -n argocd get application ggvpn-dev -o jsonpath='{.status.sync.revision}')
echo "$sha"
kubectl --context "$KUBE_CONTEXT" -n ggvpn-dev port-forward svc/ggvpn-dev-ggvpn-web 18081:80
```

Проверить `curl -fsS http://127.0.0.1:18081/ | grep 'lab — dev'`, завершить
port-forward и посмотреть diff. Код выхода 1 у diff означает наличие различий.

```bash
argocd app diff ggvpn-stage --revision "$sha"
argocd app sync ggvpn-stage --revision "$sha"
argocd app wait ggvpn-stage --health --timeout 180
kubectl --context "$KUBE_CONTEXT" -n ggvpn-stage port-forward svc/ggvpn-stage-ggvpn-web 18082:80
```

Проверка stage — `curl -fsS http://127.0.0.1:18082/ | grep 'lab — stage'`.
Если ветка ушла вперёд, stage может остаться OutOfSync до следующего ручного
продвижения. Для отката восстановить рабочую конфигурацию через revert в Git
и повторить проверку. Для снятия стенда удалить приложения командой
`argocd app delete ggvpn-dev ggvpn-stage --cascade`, проверить остаточные
ресурсы и только затем удалить созданные специально для опыта namespaces.

## Вариант на OpenStack

[Terraform](openstack/main.tf) создаёт security group, правило SSH с одного
IPv4 /32 и инстанс в существующей сети. Через cloud-init устанавливается Docker
и запускается образ из chart с тем же digest, конфигурацией Nginx и HTML
выбранного окружения. HTTP слушает на loopback VM. Floating IP не создаётся.

**Без доступа к облаку** можно запустить `bash ops/openstack/check.sh`.
Потребуются Docker и доступ к реестрам. Проверки используют mock provider.
Они не проверяют конкретный образ ОС, маршрут до инстанса и cloud-init.

**Платный запуск** требует Terraform 1.7+, отдельного тестового проекта,
доступа по SSH к частному адресу с разрешённого IP, публичного ключа в OpenStack,
образа Ubuntu 24.04 с cloud-init и исходящего доступа к apt и Docker Hub.
Загрузить авторизацию OpenStack из своего защищённого окружения. Приватный ключ
остаётся у оператора. Пример переменных требует подстановки значений проекта.

```bash
export TF_VAR_image_id='ubuntu-image-uuid'
export TF_VAR_flavor_id='flavor-id'
export TF_VAR_network_id='private-network-uuid'
export TF_VAR_key_pair='existing-key-name'
export TF_VAR_operator_cidr='192.0.2.10/32'  # заменить адресом оператора, видимым из сети VM
bash ops/openstack/lab.sh dev plan
bash ops/openstack/lab.sh dev show
```

В [обёртке](openstack/lab.sh) состояния и планы разделены по окружениям
в `$XDG_STATE_HOME/ggvpn-lab` (по умолчанию `~/.local/state/ggvpn-lab`).
Хранить их как чувствительные данные. Сценарий рассчитан на одного оператора.
Для stage заменить dev на stage во всех командах. Проверить стоимость,
проект, адрес SSH и список изменений. Следующая команда сразу применяет
сохранённый план, без дополнительного запроса подтверждения.

```bash
bash ops/openstack/lab.sh dev apply
ip=$(bash ops/openstack/lab.sh dev output)
ssh "ubuntu@$ip" 'cloud-init status --wait && curl -fsS http://127.0.0.1:18080/readyz'
```

Успешный apply означает создание VM. Готовность приложения проверяет SSH-команда.
Для диагностики открыть `/var/log/cloud-init-output.log` и `sudo docker logs lab`
на машине. После опыта проверить план удаления и подтвердить его в Terraform
через `bash ops/openstack/lab.sh dev destroy`. Проверить отсутствие VM в проекте.
