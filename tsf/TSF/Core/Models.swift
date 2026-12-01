import Foundation

enum AppRoute: String, Codable, Hashable {
    case splash
    case welcome
    case registration
    case login
    case forgotPassword
    case authenticated
}

enum RegistrationStep: Int, Codable, CaseIterable {
    case personal
    case security
    case company

    var title: String {
        switch self {
        case .personal: "Vos coordonnées"
        case .security: "Sécurisez votre compte"
        case .company: "Votre structure"
        }
    }

    var eyebrow: String { "Étape \(rawValue + 1) sur \(Self.allCases.count)" }
}

enum TransportActivity: String, Codable, CaseIterable, Identifiable {
    case taxi = "Taxi"
    case ambulance = "Ambulance"
    case vsl = "VSL"

    var id: String { rawValue }
}

struct RegistrationDraft: Codable, Equatable {
    var firstName = ""
    var lastName = ""
    var email = ""
    var phone = ""
    var password = ""
    var passwordConfirmation = ""
    var companyName = ""
    var siret = ""
    var address = ""
    var postalCode = ""
    var city = ""
    var activities: Set<TransportActivity> = []

    var hasEdits: Bool {
        !firstName.isEmpty || !lastName.isEmpty || !email.isEmpty || !phone.isEmpty ||
        !password.isEmpty || !passwordConfirmation.isEmpty || !companyName.isEmpty ||
        !siret.isEmpty || !address.isEmpty || !postalCode.isEmpty || !city.isEmpty ||
        !activities.isEmpty
    }

    private enum CodingKeys: String, CodingKey {
        case firstName, lastName, email, phone, companyName, siret, address, postalCode, city, activities
    }

    init() {}

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        firstName = try values.decodeIfPresent(String.self, forKey: .firstName) ?? ""
        lastName = try values.decodeIfPresent(String.self, forKey: .lastName) ?? ""
        email = try values.decodeIfPresent(String.self, forKey: .email) ?? ""
        phone = try values.decodeIfPresent(String.self, forKey: .phone) ?? ""
        companyName = try values.decodeIfPresent(String.self, forKey: .companyName) ?? ""
        siret = try values.decodeIfPresent(String.self, forKey: .siret) ?? ""
        address = try values.decodeIfPresent(String.self, forKey: .address) ?? ""
        postalCode = try values.decodeIfPresent(String.self, forKey: .postalCode) ?? ""
        city = try values.decodeIfPresent(String.self, forKey: .city) ?? ""
        activities = try values.decodeIfPresent(Set<TransportActivity>.self, forKey: .activities) ?? []
        password = ""
        passwordConfirmation = ""
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(firstName, forKey: .firstName)
        try values.encode(lastName, forKey: .lastName)
        try values.encode(email, forKey: .email)
        try values.encode(phone, forKey: .phone)
        try values.encode(companyName, forKey: .companyName)
        try values.encode(siret, forKey: .siret)
        try values.encode(address, forKey: .address)
        try values.encode(postalCode, forKey: .postalCode)
        try values.encode(city, forKey: .city)
        try values.encode(activities, forKey: .activities)
    }
}

struct LoginDraft: Codable, Equatable {
    var identifier = ""
    var password = ""

    private enum CodingKeys: String, CodingKey { case identifier }

    init(identifier: String = "", password: String = "") {
        self.identifier = identifier
        self.password = password
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        identifier = try values.decodeIfPresent(String.self, forKey: .identifier) ?? ""
        password = ""
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(identifier, forKey: .identifier)
    }
}

struct AppSessionState: Codable, Equatable {
    var route: AppRoute = .welcome
    var registrationStep: RegistrationStep = .personal
    var selectedSection: AppSection?
    var selectedSubsection: AppSubsection?
    var forgotEmail = ""
    var activeAccountID: UUID?

    private enum CodingKeys: String, CodingKey {
        case route, registrationStep, selectedSection, selectedSubsection, forgotEmail, activeAccountID
    }

    init(route: AppRoute = .welcome,
         registrationStep: RegistrationStep = .personal,
         selectedSection: AppSection? = nil,
         selectedSubsection: AppSubsection? = nil,
         forgotEmail: String = "",
         activeAccountID: UUID? = nil) {
        self.route = route
        self.registrationStep = registrationStep
        self.selectedSection = selectedSection
        self.selectedSubsection = selectedSubsection
        self.forgotEmail = forgotEmail
        self.activeAccountID = activeAccountID
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        route = try values.decodeIfPresent(AppRoute.self, forKey: .route) ?? .welcome
        registrationStep = try values.decodeIfPresent(RegistrationStep.self, forKey: .registrationStep) ?? .personal
        selectedSection = try values.decodeIfPresent(AppSection.self, forKey: .selectedSection)
        selectedSubsection = try values.decodeIfPresent(AppSubsection.self, forKey: .selectedSubsection)
        forgotEmail = try values.decodeIfPresent(String.self, forKey: .forgotEmail) ?? ""
        activeAccountID = try values.decodeIfPresent(UUID.self, forKey: .activeAccountID)
    }
}

enum PasswordResetStep: Equatable {
    case request
    /// Saisie immédiate d'un nouveau mot de passe. Possible en local seulement :
    /// Supabase exige un jeton de récupération.
    case createNew
    /// Un lien de récupération a été envoyé. Le serveur ne dit jamais si
    /// l'adresse existe, cet état ne présume donc rien du compte.
    case linkSent
    case unknownAccount
}

struct PasswordResetDraft: Equatable {
    var password = ""
    var confirmation = ""
}

enum AsyncActionState: Equatable {
    case idle
    case loading
    case success(String)
    case failure(String)

    var isLoading: Bool {
        if case .loading = self { true } else { false }
    }
}

enum AppSection: String, Codable, CaseIterable, Identifiable {
    case patients
    case transports
    case agenda
    case prescriptions
    case invoices
    case freeInvoices
    case transmissions
    case noemieReturns
    case financialTracking
    case reports
    case sharedTransports
    case structure
    case administration

    var id: String { rawValue }

    var title: String {
        switch self {
        case .patients: "Patients"
        case .transports: "Transports"
        case .agenda: "Agenda"
        case .prescriptions: "Prescriptions"
        case .invoices: "Factures"
        case .freeInvoices: "Factures libres"
        case .transmissions: "Télétransmissions"
        case .noemieReturns: "Retours NOEMIE"
        case .financialTracking: "Suivi financier"
        case .reports: "États"
        case .sharedTransports: "Transports partagés"
        case .structure: "Structure"
        case .administration: "Administration / Options"
        }
    }

    var icon: String {
        switch self {
        case .patients: "person.2.fill"
        case .transports: "car.side.fill"
        case .agenda: "calendar"
        case .prescriptions: "doc.text.fill"
        case .invoices: "doc.plaintext.fill"
        case .freeInvoices: "square.and.pencil"
        case .transmissions: "arrow.up.arrow.down.circle.fill"
        case .noemieReturns: "arrow.uturn.backward.circle.fill"
        case .financialTracking: "eurosign.circle.fill"
        case .reports: "chart.bar.doc.horizontal.fill"
        case .sharedTransports: "person.3.fill"
        case .structure: "building.2.fill"
        case .administration: "gearshape.fill"
        }
    }

    var summary: String {
        switch self {
        case .patients: "Retrouvez les dossiers et coordonnées de vos patients."
        case .transports: "Suivez les missions planifiées, en cours et terminées."
        case .agenda: "Visualisez les rendez-vous et disponibilités de la structure."
        case .prescriptions: "Contrôlez les prescriptions et leur état de validité."
        case .invoices: "Consultez les factures et leurs statuts de règlement."
        case .freeInvoices: "Préparez vos factures créées hors transport."
        case .transmissions: "Suivez les lots envoyés aux organismes payeurs."
        case .noemieReturns: "Analysez les retours acceptés et les rejets NOEMIE."
        case .financialTracking: "Gardez une vue claire sur les montants à traiter."
        case .reports: "Accédez aux états et exports de votre activité."
        case .sharedTransports: "Organisez les trajets qui regroupent plusieurs patients."
        case .structure: "Gérez les informations, véhicules et membres de la structure."
        case .administration: "Personnalisez le profil et les réglages de TSF."
        }
    }

}

enum AppSubsection: String, Codable, CaseIterable, Identifiable, Hashable {
    case funds
    case mutuals
    case prescribers
    case vehicles
    case drivers
    case sites
    case articles
    case miscellaneousClients
    case contacts
    case postalCodes
    case tariffs
    case vat
    case paymentMethods
    case options

    var id: String { rawValue }

    var parent: AppSection {
        switch self {
        case .funds, .mutuals, .prescribers, .vehicles, .drivers, .sites,
             .articles, .miscellaneousClients, .contacts, .postalCodes:
            .structure
        case .tariffs, .vat, .paymentMethods, .options:
            .administration
        }
    }

    var title: String {
        switch self {
        case .funds: "Caisses"
        case .mutuals: "Mutuelles"
        case .prescribers: "Prescripteurs"
        case .vehicles: "Véhicules"
        case .drivers: "Chauffeurs"
        case .sites: "Sites"
        case .articles: "Articles"
        case .miscellaneousClients: "Clients divers"
        case .contacts: "Contacts"
        case .postalCodes: "Codes postaux"
        case .tariffs: "Tarifs"
        case .vat: "TVA"
        case .paymentMethods: "Modes de règlement"
        case .options: "Options"
        }
    }

    var icon: String {
        switch self {
        case .funds: "building.columns.fill"
        case .mutuals: "cross.case.fill"
        case .prescribers: "stethoscope"
        case .vehicles: "car.side.fill"
        case .drivers: "person.text.rectangle.fill"
        case .sites: "mappin.and.ellipse"
        case .articles: "shippingbox.fill"
        case .miscellaneousClients: "person.crop.square.fill"
        case .contacts: "person.crop.circle.badge.checkmark"
        case .postalCodes: "map.fill"
        case .tariffs: "eurosign.arrow.circlepath"
        case .vat: "percent"
        case .paymentMethods: "creditcard.fill"
        case .options: "slider.horizontal.3"
        }
    }

    static var structureItems: [AppSubsection] {
        [.funds, .mutuals, .prescribers, .vehicles, .drivers, .sites,
         .articles, .miscellaneousClients, .contacts, .postalCodes]
    }

    static var administrationItems: [AppSubsection] {
        [.tariffs, .vat, .paymentMethods, .options]
    }
}

enum AppDestination: Hashable, Identifiable {
    case dashboard
    case section(AppSection)
    case subsection(AppSubsection)

    var id: String {
        switch self {
        case .dashboard: "dashboard"
        case let .section(section): "section-\(section.rawValue)"
        case let .subsection(subsection): "subsection-\(subsection.rawValue)"
        }
    }

    var title: String {
        switch self {
        case .dashboard: "TSF"
        case let .section(section): section.title
        case let .subsection(subsection): subsection.title
        }
    }
}
