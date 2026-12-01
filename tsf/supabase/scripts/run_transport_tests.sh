#!/usr/bin/env bash
# =============================================================================
# Éprouve la couche de transport HORS LIGNE.
#
# Le chiffrement, la compression et la vérification des certificats se testent
# sans réseau, sans compte, et sans rien attendre du GIE : une infrastructure de
# clés de laboratoire est fabriquée à chaque exécution, employée, puis jetée.
#
# Le test qui compte est celui qui fait relire notre objet CMS par OpenSSL. Une
# implémentation qui se vérifie elle-même ne prouve rien.
# =============================================================================

set -euo pipefail

SUPABASE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

for outil in node openssl; do
  command -v "$outil" >/dev/null 2>&1 || {
    echo "REFUS : $outil est requis pour éprouver le chiffrement." >&2
    exit 1
  }
done

# Un répertoire jetable, hors du dépôt : les clés privées de laboratoire ne
# doivent jamais s'en approcher.
PKI="$(mktemp -d "${TMPDIR:-/tmp}/tsf-pki-XXXXXX")"
nettoyer() { rm -rf "$PKI"; }
trap nettoyer EXIT

echo "== Infrastructure de clés de laboratoire =="
"$SUPABASE_DIR/scripts/make_test_pki.sh" "$PKI" | sed 's/^/  /'

echo
echo "== Tests de transport =="
TSF_TEST_PKI="$PKI" node --test "$SUPABASE_DIR"/functions/teletransmission/tests/*.test.ts

echo
echo "== TESTS DE TRANSPORT PASSÉS =="
