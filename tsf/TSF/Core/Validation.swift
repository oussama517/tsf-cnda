import Foundation

enum FieldKey: String, Hashable {
    case firstName, lastName, email, phone
    case password, passwordConfirmation
    case companyName, siret, address, postalCode, city, activities
    case identifier, forgotEmail
    /// Fiche patient : le formulaire d'inscription n'est pas le seul à devoir
    /// désigner un champ fautif.
    case nir, birthDate
}

enum Validator {
    static func personal(_ draft: RegistrationDraft) -> [FieldKey: String] {
        var errors: [FieldKey: String] = [:]
        if draft.firstName.trimmed.isEmpty { errors[.firstName] = "Renseignez votre prénom." }
        if draft.lastName.trimmed.isEmpty { errors[.lastName] = "Renseignez votre nom." }
        if !isValidEmail(draft.email) { errors[.email] = "Saisissez une adresse e-mail valide." }
        if digits(in: draft.phone).count < 10 { errors[.phone] = "Saisissez un numéro de téléphone valide." }
        return errors
    }

    static func security(_ draft: RegistrationDraft) -> [FieldKey: String] {
        var errors: [FieldKey: String] = [:]
        if !isValidPassword(draft.password) {
            errors[.password] = "Utilisez au moins 8 caractères, avec une lettre et un chiffre."
        }
        if draft.passwordConfirmation.isEmpty {
            errors[.passwordConfirmation] = "Confirmez votre mot de passe."
        } else if draft.password != draft.passwordConfirmation {
            errors[.passwordConfirmation] = "Les mots de passe ne correspondent pas."
        }
        return errors
    }

    static func company(_ draft: RegistrationDraft) -> [FieldKey: String] {
        var errors: [FieldKey: String] = [:]
        if draft.companyName.trimmed.isEmpty { errors[.companyName] = "Renseignez la raison sociale." }
        if digits(in: draft.siret).count != 14 { errors[.siret] = "Le SIRET doit comporter 14 chiffres." }
        if draft.address.trimmed.isEmpty { errors[.address] = "Renseignez l’adresse de la société." }
        if digits(in: draft.postalCode).count != 5 { errors[.postalCode] = "Le code postal doit comporter 5 chiffres." }
        if draft.city.trimmed.isEmpty { errors[.city] = "Renseignez la ville." }
        if draft.activities.isEmpty { errors[.activities] = "Sélectionnez au moins une activité." }
        return errors
    }

    static func isValidEmail(_ value: String) -> Bool {
        let value = value.trimmed
        let pattern = #"^[A-Z0-9a-z._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$"#
        return value.range(of: pattern, options: .regularExpression) != nil
    }

    static func isValidPassword(_ value: String) -> Bool {
        value.count >= 8 && value.rangeOfCharacter(from: .letters) != nil && value.rangeOfCharacter(from: .decimalDigits) != nil
    }

    static func digits(in value: String) -> String {
        value.filter(\.isNumber)
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

