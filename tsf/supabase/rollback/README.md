# Rollback des migrations

La CLI Supabase ne gère pas de `down` natif : la convention retenue est un
fichier miroir par migration, portant le même nom.

À appliquer dans l'ordre **décroissant**, et uniquement jusqu'à la migration
visée :

```bash
psql -v ON_ERROR_STOP=1 -d "$TSF_DB" -f supabase/rollback/20260828120400_registration_and_engines.sql
psql -v ON_ERROR_STOP=1 -d "$TSF_DB" -f supabase/rollback/20260828120300_rls_policies.sql
# etc.
```

Les rollbacks des migrations 20260828120100 et 20260828120200 **détruisent des
données** : ils suppriment les tables. En développement, `scripts/db_reset.sh`
est plus direct et plus sûr.
