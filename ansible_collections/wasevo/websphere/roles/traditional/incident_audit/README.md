# traditional/incident_audit

Audit et analyse d'incident WebSphere : **qui, quoi, quand, comment**, rapport HTML et JSON envoyé par mail.

```sh
# 1. Activer l'audit de sécurité (une fois), puis redémarrer la cellule
ansible-playbook -i inventories/aix ansible_collections/wasevo/websphere/playbooks/traditional_incident_audit.yml \
  -e incident_audit_action=enable
# 2. Après un incident
ansible-playbook -i inventories/aix .../traditional_incident_audit.yml \
  -e incident_audit_mail_to=equipe@example.com -e incident_audit_smtp_host=smtp.example.com
```

| Question | Source |
|---|---|
| Qui | journaux d'audit binaires (`binaryAuditLogReader`), une heure avant l'incident jusqu'au rétablissement |
| Quoi | codes des messages de `SystemOut`, `startServer`, `native_stderr` |
| Quand | premier message grave ; rétablissement au `WSVR0001I` / `ADMU3000I` suivant (`WSVR0606W` pour des threads bloqués) |
| Comment | type d'erreur, piste intégrée, proposition Copilot |

## Formulaire AWX

| Champ | Variable | Vide |
|---|---|---|
| Environment (`TEST`, `DEV01`, ... `PROD`) | `was_environment` | obligatoire |
| Application server (un ou plusieurs, séparés par des virgules) | `incident_audit_server` | tous |
| Application | `incident_audit_application` | toutes |
| Incident: from / to (`10/12/2026 08:00`) | `incident_audit_start` / `_end` | dernières heures |

La plage porte sur le **début** de l'incident ; le rétablissement est cherché aussi après la fin.
L'environnement donne le nom de la cellule et le rapport signale si elle n'est pas sur les
machines analysées. Il ne choisit pas les machines : c'est le rôle de l'inventaire.

## Livrable (`incident_audit_delivery`)

- `html` : le rapport `rapport.html` en pièce jointe.
- `package` : une archive zip avec `rapport.html`, `rapport.json`, les extraits de journaux,
  les commandes système et la sortie du lecteur d'audit. Les mots de passe et jetons repérés
  sont masqués, mais le package garde noms, adresses et utilisateurs : à diffuser en conséquence.

## Prérequis

- Sécurité globale activée ; le compte `wsadmin` a le rôle **auditor**.
- L'audit ne contient que ce qui s'est passé **après** son activation et le redémarrage.
- `community.general` pour le mail.
- Copilot : CLI GitHub Copilot (`@github/copilot`) dans l'Execution Environment, et un jeton
  « fine-grained » avec la permission *Copilot Requests* dans `COPILOT_GITHUB_TOKEN`
  (credential AWX). Sans eux, le rapport part avec les pistes intégrées.
- Secrets, tous par variables d'environnement : `WAS_AUDITOR_PASSWORD`,
  `WAS_AUDIT_KEYSTORE_PASSWORD`, `SMTP_USER`, `SMTP_PASSWORD`, `COPILOT_GITHUB_TOKEN`.

## Données envoyées à Copilot

Au plus 15 messages pour 3 incidents. Mots de passe, adresses IP et mail, DN, URL, cibles
JDBC, noms de machines et utilisateurs repérés sont masqués. Ce masquage est fait au mieux :
vérifiez que votre politique de sécurité autorise cet envoi, ou mettez
`incident_audit_ai_provider=none`. Ajoutez vos propres mots dans `incident_audit_redact`.

## À valider sur une vraie cellule

Testé avec la fausse cellule seulement : la sortie de `getAuditPolicy`, la forme du rapport de
`binaryAuditLogReader`, le format de date de vos journaux (`incident_audit_log_date_order`),
et l'appel réel de la CLI Copilot.
