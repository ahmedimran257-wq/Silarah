import '../legal_documents.dart';

/// French version of the Refund Policy (policy 2.6.0). Mirrors
/// [LegalDocuments.refund] section for section; update both together.
const refundFr = LegalDocument(
  id: 'refund_policy',
  slug: 'refund-policy',
  title: 'Politique de remboursement',
  summary:
      'Le traitement de l’annulation des abonnements, des remboursements gérés par la boutique, des frais en double et des changements de droits d’accès.',
  sections: [
    LegalSection('1. Portée',
        'La présente Politique s’applique aux abonnements et fonctionnalités payants de Silarah. Silarah n’impose pas de règle absolue de « aucun remboursement ». Le prix total, la devise, la période de facturation, la date de renouvellement, l’essai et les avantages inclus affichés dans Google Play et sur l’écran d’achat régissent la transaction, sous réserve du droit de la consommation auquel on ne peut renoncer.'),
    LegalSection('2. Achats dans l’App Store',
        'Apple traite les paiements de l’App Store et décide de l’admissibilité aux remboursements. Demandez un remboursement sur reportaproblem.apple.com ou auprès du soutien d’Apple. Silarah ne peut pas émettre directement un remboursement Apple. L’annulation d’un abonnement Apple empêche les renouvellements futurs, mais ne rembourse pas automatiquement la période en cours.'),
    LegalSection('3. Achats dans Google Play',
        'Google Play traite les paiements Android. Utilisez le lien Gérer l’abonnement dans l’application ou le Centre des abonnements Google Play pour mettre fin aux renouvellements futurs. Google indique qu’un remboursement peut être offert dans les 48 heures selon les détails de l’achat; après 48 heures, communiquez avec le soutien de Silarah pour un dépannage et un examen équitable selon la présente Politique. Google peut également émettre des remboursements selon ses propres règles ou la loi applicable. Lorsque les contrôles de la plateforme le permettent, Silarah peut soumettre une mesure de remboursement et de révocation, mais une demande ne garantit pas l’approbation.'),
    LegalSection('4. Admissibilité et examen équitable',
        'En règle générale, un abonnement Google Play annulé ne donne pas droit au remboursement de la période de facturation en cours, l’accès étant maintenu jusqu’à la fin de cette période, mais des exceptions et des droits impératifs demeurent. Un remboursement n’est pas automatiquement dû parce que vous n’avez pas trouvé de correspondance, avez changé d’avis, n’avez pas utilisé le Service, n’étiez pas compatible avec un autre membre ou avez perdu l’accès à la suite d’une violation des politiques établie. Nous ou Google Play examinerons équitablement les frais non autorisés ou en double, le défaut important de fournir les fonctionnalités achetées, les renseignements d’achat trompeurs, les frais erronés et les droits prévus par le droit de la consommation applicable. Nous pouvons demander le numéro de commande, la date, la plateforme et une description du problème — jamais les données complètes de votre carte ni un code à usage unique.'),
    LegalSection('5. Annulation, suppression et droits d’accès',
        'Supprimer l’application, mettre un profil en pause ou supprimer un compte Silarah n’annule pas la facturation Google Play. Annulez dans Google Play avant la date de renouvellement qui y est indiquée. Un remboursement accordé peut révoquer immédiatement l’accès Premium. Une annulation sans remboursement maintient normalement l’accès jusqu’à la fin de la période payée. Si Silarah cesse d’offrir une fonctionnalité payante pendant une période active, nous fournirons un substitut raisonnable, un accès continu, une prolongation ou un remboursement lorsque les circonstances et la loi l’exigent.'),
    LegalSection('6. Essais et renouvellements',
        'Si un essai est offert, sa durée et le prix de conversion sont affichés avant l’achat. Sauf indication contraire de la boutique, il se convertit en abonnement payant à renouvellement automatique, sauf s’il est annulé avant l’échéance affichée. Les paramètres du compte de la boutique font foi quant à l’état du renouvellement.'),
    LegalSection('7. États-Unis et Canada',
        'Les membres des États américains qui accordent des droits supplémentaires aux abonnés de services de rencontre peuvent annuler un abonnement payant dans les trois jours ouvrables suivant l’achat pour obtenir le remboursement du montant payé, et peuvent demander le remboursement de la portion inutilisée en cas de décès, d’invalidité ou de déménagement dans un lieu où le Service n’est pas offert, comme le prévoit l’article 13 des Conditions. Écrivez à support@silarah.com avec votre numéro de commande Google Play ou demandez le remboursement dans Google Play; nous rembourserons un achat admissible au moyen de la Google Play Console. Les membres au Canada conservent tous les droits de remboursement et d’annulation prévus par la loi sur la protection du consommateur de leur province, y compris la Loi sur la protection du consommateur du Québec pour les contrats conclus à distance.'),
    LegalSection('8. Comment obtenir de l’aide',
        'Pour une enquête sur la facturation, écrivez à support@silarah.com en indiquant l’adresse courriel de votre compte Silarah, la boutique, le numéro de commande et la date des frais. Nous nous efforçons d’accuser réception rapidement des demandes de soutien, mais les délais d’examen de la boutique et de règlement bancaire échappent à notre contrôle. La présente Politique ne limite pas les droits prévus par la loi auxquels on ne peut renoncer.'),
  ],
);
