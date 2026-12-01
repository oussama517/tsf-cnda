TRAÇABILITÉ INTERNE — HK INVEST, TSF 1.0, pré-examen CNDA Taxis
Établie le 23/11/2026 17:38:52 (heure de Paris). Pièces d'appui ; les preuves exigées par le CNDA sont
dans les dossiers 01 à 06.

Journal_des_envois.csv
  Une ligne par lot transmis, lue en base au moment de la construction du dossier : fichier,
  empreintes (en base, un enregistrement par ligne ; transmis, enregistrements bout à bout),
  tentative acceptée, sujet SMTP, compostage, réponse du relais, date d'envoi, statut du lot.

b2_lisibles/
  Chaque fichier B2 transmis, un enregistrement de 128 caractères par ligne, pour la lecture.
  Chacune a été contrôlée : remise bout à bout, elle redonne exactement le fichier transmis.

606b_provenance/
  Pour chaque 606b déposé : date et mode de production dans TSF, empreinte, contrôle contre le
  document conservé par le serveur, relecture. Les chemins cités renvoient au dossier de travail.
  Les 606b des cas 19 et 23 produits avant la correction du générateur, non conformes, ne sont
  pas repris ici : ils restent hors de ce dossier, marqués NE PAS DÉPOSER.

captures_preparation/
  Copies d'écran prises pendant la préparation des premiers envois (cas 01 et 02), depuis
  l'application TSF connectée au serveur réel. Non exigées par le CNDA.

Les preuves d'envoi par cas (journal local écrit au moment de l'envoi, et pour le cas 01 le
journal du relais montrant la remise au RSV) sont dans 02_Cas_passants/CASxx/preuve_envoi/ et
04_Test_technique/TECH1/preuve_envoi/.
