#!/usr/bin/env bash
# =============================================================================
# Fabrique une infrastructure de clés LOCALE pour éprouver le chiffrement.
#
# CE QUE CES CERTIFICATS SONT, ET CE QU'ILS NE SONT PAS
#
# Ce sont des certificats de laboratoire, signés par une autorité que ce script
# vient de créer. Ils ne viennent pas du GIE SESAM-Vitale, ne prétendent pas
# l'imiter, et ne valideront jamais un flux réel. Leur seul rôle est de faire
# tourner la chaîne — chiffrement, vérification, révocation — sans réseau et
# sans attendre personne.
#
# Le jour où le GIE remet les siens, rien de ce qui est testé ici ne change :
# seuls le magasin de certificats et les valeurs attendues du sujet sont
# raccordés. C'est tout l'objet de l'exercice.
#
# CE QUI EST PRODUIT
#
#   racine.crt                l'autorité racine du laboratoire
#   intermediaire.crt/.key    l'autorité qui signe les destinataires
#   destinataire.crt/.key     un certificat valide, avec SAN et Key Usage
#   revoque.crt/.key          un certificat révoqué, présent dans la LCR
#   perime.crt/.key           un certificat dont la validité est passée
#   lcr.pem                   la liste de révocation de l'intermédiaire
#
# Les clés privées produites ici sont des clés de laboratoire, écrites dans un
# répertoire de travail jetable. Aucune ne doit jamais rejoindre le dépôt : le
# contrôle « aucun secret dans supabase/ » de run_tests.sh y veille.
# =============================================================================

set -euo pipefail

DEST="${1:-}"
if [[ -z "$DEST" ]]; then
  echo "usage: make_test_pki.sh <répertoire de sortie>" >&2
  exit 1
fi

mkdir -p "$DEST"
cd "$DEST"

# L'adresse que portera le certificat destinataire. Elle suit la forme
# XXYYY@YYY.XX.rss.fr d'ETS-DT-001 § 4.1.3 parce que la vérification du
# SubjectAltName la compare à celle que le fichier produit — mais c'est une
# adresse de laboratoire, pas une boîte du Réseau SESAM-Vitale.
BAL="${TSF_TEST_BAL:-01996@996.01.rss.fr}"
# Le hachage des signatures. SHA-256 par défaut ; « sha1 » reproduit l'IGC OSI
# de test du frontal de Validation, relevée en SHA-1 sur l'annuaire réel.
DIGEST="${TSF_TEST_DIGEST:-sha256}"

# Les composantes du sujet sont volontairement marquées « LOCALE » : personne ne
# doit pouvoir confondre ces certificats avec ceux de l'IGC OSI.
ORG="TSF-LABO"
OU="AC-FACTURATION-LOCALE"

# ---------------------------------------------------------------------------
# Configuration minimale de l'autorité intermédiaire.
# ---------------------------------------------------------------------------
mkdir -p ca/newcerts
: > ca/index.txt
echo 1000 > ca/serial
echo 1000 > ca/crlnumber

cat > ca/openssl.cnf <<CNF
[ ca ]
default_ca = CA_default

[ CA_default ]
dir               = ./ca
database          = \$dir/index.txt
new_certs_dir     = \$dir/newcerts
serial            = \$dir/serial
crlnumber         = \$dir/crlnumber
certificate       = ./intermediaire.crt
private_key       = ./intermediaire.key
default_md        = $DIGEST
policy            = policy_libre
email_in_dn       = no
rand_serial       = no
unique_subject    = no
copy_extensions   = copy

[ policy_libre ]
countryName             = optional
stateOrProvinceName     = optional
organizationName        = optional
organizationalUnitName  = optional
commonName              = supplied
emailAddress            = optional

[ req ]
distinguished_name = dn
prompt             = no

[ dn ]

[ v3_ca ]
basicConstraints = critical,CA:TRUE
keyUsage         = critical,keyCertSign,cRLSign

[ v3_destinataire ]
basicConstraints       = critical,CA:FALSE
# ETS-DT-001 § 6.2.4 : « Le Key Usage doit contenir Digital Signature,
# KeyEncipherment, NonRepudiation ». L'extension est critique.
keyUsage               = critical,digitalSignature,keyEncipherment,nonRepudiation
subjectAltName         = email:$BAL

[ v3_sans_usage ]
basicConstraints       = critical,CA:FALSE
subjectAltName         = email:$BAL
CNF

# ---------------------------------------------------------------------------
# L'autorité racine, puis l'intermédiaire qu'elle signe.
# ---------------------------------------------------------------------------
openssl req -x509 -newkey rsa:2048 -$DIGEST -days 3650 -nodes \
  -keyout racine.key -out racine.crt \
  -subj "/C=FR/O=$ORG/CN=AC RACINE LOCALE" \
  -addext "basicConstraints=critical,CA:TRUE" \
  -addext "keyUsage=critical,keyCertSign,cRLSign" 2>/dev/null

openssl req -newkey rsa:2048 -$DIGEST -nodes \
  -keyout intermediaire.key -out intermediaire.csr \
  -subj "/C=FR/O=$ORG/OU=$OU/CN=AC FACTURATION LOCALE" 2>/dev/null

openssl x509 -req -in intermediaire.csr -CA racine.crt -CAkey racine.key \
  -CAcreateserial -out intermediaire.crt -days 3650 -$DIGEST \
  -extfile ca/openssl.cnf -extensions v3_ca 2>/dev/null

# ---------------------------------------------------------------------------
# Trois destinataires : un valide, un qui sera révoqué, un déjà périmé.
# ---------------------------------------------------------------------------
emettre() {
  local nom="$1" jours="$2" ext="$3" debut="${4:-}"
  openssl req -newkey rsa:2048 -$DIGEST -nodes \
    -keyout "$nom.key" -out "$nom.csr" \
    -subj "/C=FR/O=$ORG/OU=$OU/CN=$BAL" 2>/dev/null
  if [[ -n "$debut" ]]; then
    openssl ca -batch -config ca/openssl.cnf -extensions "$ext" \
      -startdate "$debut" -enddate "$jours" \
      -in "$nom.csr" -out "$nom.crt" -notext 2>/dev/null
  else
    openssl ca -batch -config ca/openssl.cnf -extensions "$ext" \
      -days "$jours" -in "$nom.csr" -out "$nom.crt" -notext 2>/dev/null
  fi
}

emettre destinataire 730 v3_destinataire
emettre revoque      730 v3_destinataire
emettre sans_usage   730 v3_sans_usage
# Un certificat dont la fenêtre de validité est entièrement passée.
emettre perime "20200101000000Z" v3_destinataire "20190101000000Z"

# ---------------------------------------------------------------------------
# La révocation, et la liste qui la publie.
# ---------------------------------------------------------------------------
openssl ca -batch -config ca/openssl.cnf -revoke revoque.crt 2>/dev/null
openssl ca -batch -config ca/openssl.cnf -gencrl -out lcr.pem -crldays 30 2>/dev/null

# ---------------------------------------------------------------------------
# Un peu de ménage : les demandes de signature n'ont plus d'utilité.
# ---------------------------------------------------------------------------
rm -f ./*.csr

echo "PKI de laboratoire créée dans $DEST"
echo "  destinataire valide : $(openssl x509 -in destinataire.crt -noout -serial)"
echo "  révoqué             : $(openssl x509 -in revoque.crt -noout -serial)"
echo "  périmé              : $(openssl x509 -in perime.crt -noout -serial)"
echo "  BAL portée par le SubjectAltName : $BAL"
