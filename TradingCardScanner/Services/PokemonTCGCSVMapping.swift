import Foundation

/// Reviewed 2026-09-30 against TCGdex identities and TCGplayer product records.
/// Pricing/finish evidence only: this table grants no scanner authority.
enum PokemonTCGCSVMapping {
    struct Entry: Sendable, Equatable {
        let cardID: String
        let groupID: Int
        let productID: Int
        let printedNumber: String
        let productName: String
        let lane: String

        init(
            cardID: String,
            groupID: Int,
            productID: Int,
            printedNumber: String,
            productName: String,
            lane: String = "Holofoil"
        ) {
            self.cardID = cardID
            self.groupID = groupID
            self.productID = productID
            self.printedNumber = printedNumber
            self.productName = productName
            self.lane = lane
        }

        var setID: String { groupID == 24461 ? "mee" : (groupID == 24722 ? "30th" : "30th-c") }

        var variantID: String? {
            switch lane {
            case "Normal", "1st Edition", "Unlimited":
                return PhysicalVariant.normal.id
            case "Holofoil", "1st Edition Holofoil", "Unlimited Holofoil":
                return PhysicalVariant.holo.id
            case "Reverse Holofoil":
                return PhysicalVariant.reverse.id
            default:
                return nil
            }
        }

        var acceptedPrintRuns: [PokemonPrintRun?] {
            switch lane {
            case "Normal", "Holofoil", "Reverse Holofoil":
                return [nil, .unlimited]
            case "1st Edition", "1st Edition Holofoil":
                return [.firstEdition]
            case "Unlimited", "Unlimited Holofoil":
                return [.unlimited]
            default:
                return []
            }
        }

        var sourceVariantID: String {
            switch lane {
            case "Normal": return "normal"
            case "Holofoil": return "holofoil"
            case "Reverse Holofoil": return "reverse-holofoil"
            case "1st Edition": return "1st-edition"
            case "Unlimited": return "unlimited"
            case "1st Edition Holofoil": return "1st-edition-holofoil"
            case "Unlimited Holofoil": return "unlimited-holofoil"
            default: return lane.lowercased().replacingOccurrences(of: " ", with: "-")
            }
        }

        func matches(variant: PhysicalVariant?, printRun: PokemonPrintRun?) -> Bool {
            switch lane {
            case "Normal":
                return variant == .normal && (printRun == nil || printRun == .unlimited)
            case "Holofoil":
                return variant == .holo && (printRun == nil || printRun == .unlimited)
            case "Reverse Holofoil":
                return variant == .reverse && (printRun == nil || printRun == .unlimited)
            case "1st Edition":
                return variant == .normal && printRun == .firstEdition
            case "Unlimited":
                return variant == .normal && printRun == .unlimited
            case "1st Edition Holofoil":
                return variant == .holo && printRun == .firstEdition
            case "Unlimited Holofoil":
                return variant == .holo && printRun == .unlimited
            default:
                return false
            }
        }

        /// Provider-local numbering can differ from the physical reprint's
        /// original fraction (Genesect is internal 004, printed 11/101).
        /// Validate both the declared source key and its independently named
        /// card before allowing the reviewed product into a paid lookup.
        func matches(_ card: TCGdexCard) -> Bool {
            let expectedLocalID = setID == "mee" ? printedNumber : String(cardID.dropFirst(setID.count + 1))
            return card.id == cardID && card.set.id == setID
                && CatalogIdentityNormalization.localNumber(card.localId)
                    == CatalogIdentityNormalization.localNumber(expectedLocalID)
                && CatalogIdentityNormalization.namesMatch(imported: card.name, catalog: productName)
        }
    }

    static let entries: [Entry] = [
        Entry(cardID: "tcgplayer:713248", groupID: 24461, productID: 713248, printedNumber: "009", productName: "Basic Grass Energy - 009 (30th Celebration)"),
        Entry(cardID: "tcgplayer:713249", groupID: 24461, productID: 713249, printedNumber: "010", productName: "Basic Fire Energy - 010 (30th Celebration)"),
        Entry(cardID: "tcgplayer:713250", groupID: 24461, productID: 713250, printedNumber: "011", productName: "Basic Water Energy - 011 (30th Celebration)"),
        Entry(cardID: "tcgplayer:713251", groupID: 24461, productID: 713251, printedNumber: "012", productName: "Basic Lightning Energy - 012 (30th Celebration)"),
        Entry(cardID: "tcgplayer:713252", groupID: 24461, productID: 713252, printedNumber: "013", productName: "Basic Psychic Energy - 013 (30th Celebration)"),
        Entry(cardID: "tcgplayer:713253", groupID: 24461, productID: 713253, printedNumber: "014", productName: "Basic Fighting Energy - 014 (30th Celebration)"),
        Entry(cardID: "tcgplayer:713254", groupID: 24461, productID: 713254, printedNumber: "015", productName: "Basic Darkness Energy - 015 (30th Celebration)"),
        Entry(cardID: "tcgplayer:713255", groupID: 24461, productID: 713255, printedNumber: "016", productName: "Basic Metal Energy - 016 (30th Celebration)"),
        Entry(cardID: "30th-001", groupID: 24722, productID: 716435, printedNumber: "001/128", productName: "Exeggcute"),
        Entry(cardID: "30th-002", groupID: 24722, productID: 716436, printedNumber: "002/128", productName: "Alolan Exeggutor - 002/128"),
        Entry(cardID: "30th-003", groupID: 24722, productID: 716437, printedNumber: "003/128", productName: "Volbeat"),
        Entry(cardID: "30th-004", groupID: 24722, productID: 716438, printedNumber: "004/128", productName: "Illumise"),
        Entry(cardID: "30th-005", groupID: 24722, productID: 716439, printedNumber: "005/128", productName: "Tropius"),
        Entry(cardID: "30th-006", groupID: 24722, productID: 716440, printedNumber: "006/128", productName: "Cherubi"),
        Entry(cardID: "30th-007", groupID: 24722, productID: 716441, printedNumber: "007/128", productName: "Cherrim"),
        Entry(cardID: "30th-008", groupID: 24722, productID: 716442, printedNumber: "008/128", productName: "Vivillon"),
        Entry(cardID: "30th-009", groupID: 24722, productID: 716443, printedNumber: "009/128", productName: "Vulpix"),
        Entry(cardID: "30th-010", groupID: 24722, productID: 716444, printedNumber: "010/128", productName: "Ninetales"),
        Entry(cardID: "30th-011", groupID: 24722, productID: 716445, printedNumber: "011/128", productName: "Moltres - 011/128"),
        Entry(cardID: "30th-012", groupID: 24722, productID: 716446, printedNumber: "012/128", productName: "Ho-Oh"),
        Entry(cardID: "30th-013", groupID: 24722, productID: 696830, printedNumber: "013/128", productName: "Victini"),
        Entry(cardID: "30th-014", groupID: 24722, productID: 716447, printedNumber: "014/128", productName: "Reshiram"),
        Entry(cardID: "30th-015", groupID: 24722, productID: 716448, printedNumber: "015/128", productName: "Fuecoco ex - 015/128"),
        Entry(cardID: "30th-016", groupID: 24722, productID: 716449, printedNumber: "016/128", productName: "Slowpoke"),
        Entry(cardID: "30th-017", groupID: 24722, productID: 716450, printedNumber: "017/128", productName: "Lapras - 017/128"),
        Entry(cardID: "30th-018", groupID: 24722, productID: 716451, printedNumber: "018/128", productName: "Articuno - 018/128"),
        Entry(cardID: "30th-019", groupID: 24722, productID: 716452, printedNumber: "019/128", productName: "Kyogre"),
        Entry(cardID: "30th-020", groupID: 24722, productID: 716453, printedNumber: "020/128", productName: "Palkia"),
        Entry(cardID: "30th-021", groupID: 24722, productID: 696676, printedNumber: "021/128", productName: "Greninja ex - 021/128"),
        Entry(cardID: "30th-022", groupID: 24722, productID: 716454, printedNumber: "022/128", productName: "Wishiwashi"),
        Entry(cardID: "30th-023", groupID: 24722, productID: 712934, printedNumber: "023/128", productName: "Pikachu - 023/128"),
        Entry(cardID: "30th-024", groupID: 24722, productID: 716309, printedNumber: "024/128", productName: "Pikachu - 024/128"),
        Entry(cardID: "30th-025", groupID: 24722, productID: 712935, printedNumber: "025/128", productName: "Pikachu - 025/128"),
        Entry(cardID: "30th-026", groupID: 24722, productID: 712936, printedNumber: "026/128", productName: "Pikachu - 026/128"),
        Entry(cardID: "30th-027", groupID: 24722, productID: 716310, printedNumber: "027/128", productName: "Pikachu - 027/128"),
        Entry(cardID: "30th-028", groupID: 24722, productID: 712937, printedNumber: "028/128", productName: "Pikachu - 028/128"),
        Entry(cardID: "30th-029", groupID: 24722, productID: 716311, printedNumber: "029/128", productName: "Pikachu - 029/128"),
        Entry(cardID: "30th-030", groupID: 24722, productID: 712938, printedNumber: "030/128", productName: "Pikachu - 030/128"),
        Entry(cardID: "30th-031", groupID: 24722, productID: 716312, printedNumber: "031/128", productName: "Pikachu - 031/128"),
        Entry(cardID: "30th-032", groupID: 24722, productID: 712939, printedNumber: "032/128", productName: "Pikachu - 032/128"),
        Entry(cardID: "30th-033", groupID: 24722, productID: 712940, printedNumber: "033/128", productName: "Pikachu - 033/128"),
        Entry(cardID: "30th-034", groupID: 24722, productID: 712941, printedNumber: "034/128", productName: "Pikachu - 034/128"),
        Entry(cardID: "30th-035", groupID: 24722, productID: 716313, printedNumber: "035/128", productName: "Pikachu - 035/128"),
        Entry(cardID: "30th-036", groupID: 24722, productID: 696680, printedNumber: "036/128", productName: "Pikachu - 036/128"),
        Entry(cardID: "30th-037", groupID: 24722, productID: 696681, printedNumber: "037/128", productName: "Pikachu - 037/128"),
        Entry(cardID: "30th-038", groupID: 24722, productID: 712942, printedNumber: "038/128", productName: "Pikachu - 038/128"),
        Entry(cardID: "30th-039", groupID: 24722, productID: 712943, printedNumber: "039/128", productName: "Pikachu - 039/128"),
        Entry(cardID: "30th-040", groupID: 24722, productID: 712944, printedNumber: "040/128", productName: "Pikachu - 040/128"),
        Entry(cardID: "30th-041", groupID: 24722, productID: 712945, printedNumber: "041/128", productName: "Pikachu - 041/128"),
        Entry(cardID: "30th-042", groupID: 24722, productID: 712946, printedNumber: "042/128", productName: "Pikachu - 042/128"),
        Entry(cardID: "30th-043", groupID: 24722, productID: 712947, printedNumber: "043/128", productName: "Pikachu - 043/128"),
        Entry(cardID: "30th-044", groupID: 24722, productID: 712948, printedNumber: "044/128", productName: "Pikachu - 044/128"),
        Entry(cardID: "30th-045", groupID: 24722, productID: 716314, printedNumber: "045/128", productName: "Pikachu - 045/128"),
        Entry(cardID: "30th-046", groupID: 24722, productID: 716315, printedNumber: "046/128", productName: "Pikachu - 046/128"),
        Entry(cardID: "30th-047", groupID: 24722, productID: 696682, printedNumber: "047/128", productName: "Pikachu - 047/128"),
        Entry(cardID: "30th-048", groupID: 24722, productID: 716316, printedNumber: "048/128", productName: "Pikachu - 048/128"),
        Entry(cardID: "30th-049", groupID: 24722, productID: 712949, printedNumber: "049/128", productName: "Pikachu - 049/128"),
        Entry(cardID: "30th-050", groupID: 24722, productID: 712950, printedNumber: "050/128", productName: "Pikachu - 050/128"),
        Entry(cardID: "30th-051", groupID: 24722, productID: 716317, printedNumber: "051/128", productName: "Pikachu - 051/128"),
        Entry(cardID: "30th-052", groupID: 24722, productID: 716318, printedNumber: "052/128", productName: "Pikachu - 052/128"),
        Entry(cardID: "30th-053", groupID: 24722, productID: 712951, printedNumber: "053/128", productName: "Pikachu ex - 053/128"),
        Entry(cardID: "30th-054", groupID: 24722, productID: 712952, printedNumber: "054/128", productName: "Pikachu ex - 054/128"),
        Entry(cardID: "30th-055", groupID: 24722, productID: 716455, printedNumber: "055/128", productName: "Zapdos - 055/128"),
        Entry(cardID: "30th-056", groupID: 24722, productID: 716456, printedNumber: "056/128", productName: "Zekrom"),
        Entry(cardID: "30th-057", groupID: 24722, productID: 696831, printedNumber: "057/128", productName: "Zeraora"),
        Entry(cardID: "30th-058", groupID: 24722, productID: 716457, printedNumber: "058/128", productName: "Toxel"),
        Entry(cardID: "30th-059", groupID: 24722, productID: 716458, printedNumber: "059/128", productName: "Toxtricity - 059/128"),
        Entry(cardID: "30th-060", groupID: 24722, productID: 716459, printedNumber: "060/128", productName: "Toxtricity - 060/128"),
        Entry(cardID: "30th-061", groupID: 24722, productID: 716460, printedNumber: "061/128", productName: "Morpeko - 061/128"),
        Entry(cardID: "30th-062", groupID: 24722, productID: 716461, printedNumber: "062/128", productName: "Miraidon"),
        Entry(cardID: "30th-063", groupID: 24722, productID: 716462, printedNumber: "063/128", productName: "Mewtwo"),
        Entry(cardID: "30th-064", groupID: 24722, productID: 716463, printedNumber: "064/128", productName: "Mewtwo ex - 064/128"),
        Entry(cardID: "30th-065", groupID: 24722, productID: 716464, printedNumber: "065/128", productName: "Mew"),
        Entry(cardID: "30th-066", groupID: 24722, productID: 716465, printedNumber: "066/128", productName: "Mew ex - 066/128"),
        Entry(cardID: "30th-067", groupID: 24722, productID: 716466, printedNumber: "067/128", productName: "Marill"),
        Entry(cardID: "30th-068", groupID: 24722, productID: 716467, printedNumber: "068/128", productName: "Azumarill"),
        Entry(cardID: "30th-069", groupID: 24722, productID: 696678, printedNumber: "069/128", productName: "Espeon"),
        Entry(cardID: "30th-070", groupID: 24722, productID: 696834, printedNumber: "070/128", productName: "Espeon ex"),
        Entry(cardID: "30th-071", groupID: 24722, productID: 696677, printedNumber: "071/128", productName: "Sylveon ex - 071/128"),
        Entry(cardID: "30th-072", groupID: 24722, productID: 716468, printedNumber: "072/128", productName: "Unown"),
        Entry(cardID: "30th-073", groupID: 24722, productID: 716469, printedNumber: "073/128", productName: "Drifloon - 073/128"),
        Entry(cardID: "30th-074", groupID: 24722, productID: 716470, printedNumber: "074/128", productName: "Cresselia"),
        Entry(cardID: "30th-075", groupID: 24722, productID: 716471, printedNumber: "075/128", productName: "Chandelure - 075/128"),
        Entry(cardID: "30th-076", groupID: 24722, productID: 716472, printedNumber: "076/128", productName: "Xerneas"),
        Entry(cardID: "30th-077", groupID: 24722, productID: 716473, printedNumber: "077/128", productName: "Comfey"),
        Entry(cardID: "30th-078", groupID: 24722, productID: 716474, printedNumber: "078/128", productName: "Cosmog"),
        Entry(cardID: "30th-079", groupID: 24722, productID: 716475, printedNumber: "079/128", productName: "Cosmoem"),
        Entry(cardID: "30th-080", groupID: 24722, productID: 716476, printedNumber: "080/128", productName: "Lunala"),
        Entry(cardID: "30th-081", groupID: 24722, productID: 716477, printedNumber: "081/128", productName: "Gimmighoul"),
        Entry(cardID: "30th-082", groupID: 24722, productID: 716478, printedNumber: "082/128", productName: "Groudon"),
        Entry(cardID: "30th-083", groupID: 24722, productID: 716479, printedNumber: "083/128", productName: "Lucario"),
        Entry(cardID: "30th-084", groupID: 24722, productID: 716480, printedNumber: "084/128", productName: "Seismitoad"),
        Entry(cardID: "30th-085", groupID: 24722, productID: 716481, printedNumber: "085/128", productName: "Lycanroc - 085/128"),
        Entry(cardID: "30th-086", groupID: 24722, productID: 716482, printedNumber: "086/128", productName: "Koraidon"),
        Entry(cardID: "30th-087", groupID: 24722, productID: 716483, printedNumber: "087/128", productName: "Nidoran F"),
        Entry(cardID: "30th-088", groupID: 24722, productID: 716484, printedNumber: "088/128", productName: "Nidorina"),
        Entry(cardID: "30th-089", groupID: 24722, productID: 714359, printedNumber: "089/128", productName: "Alolan Meowth - 089/128"),
        Entry(cardID: "30th-090", groupID: 24722, productID: 716485, printedNumber: "090/128", productName: "Gengar ex - 090/128"),
        Entry(cardID: "30th-091", groupID: 24722, productID: 696679, printedNumber: "091/128", productName: "Umbreon"),
        Entry(cardID: "30th-092", groupID: 24722, productID: 696835, printedNumber: "092/128", productName: "Umbreon ex"),
        Entry(cardID: "30th-093", groupID: 24722, productID: 716486, printedNumber: "093/128", productName: "Murkrow"),
        Entry(cardID: "30th-094", groupID: 24722, productID: 716487, printedNumber: "094/128", productName: "Scraggy - 094/128"),
        Entry(cardID: "30th-095", groupID: 24722, productID: 716488, printedNumber: "095/128", productName: "Zorua"),
        Entry(cardID: "30th-096", groupID: 24722, productID: 716489, printedNumber: "096/128", productName: "Zoroark"),
        Entry(cardID: "30th-097", groupID: 24722, productID: 716490, printedNumber: "097/128", productName: "Deino"),
        Entry(cardID: "30th-098", groupID: 24722, productID: 716491, printedNumber: "098/128", productName: "Zweilous"),
        Entry(cardID: "30th-099", groupID: 24722, productID: 716492, printedNumber: "099/128", productName: "Hydreigon"),
        Entry(cardID: "30th-100", groupID: 24722, productID: 716493, printedNumber: "100/128", productName: "Yveltal"),
        Entry(cardID: "30th-101", groupID: 24722, productID: 716494, printedNumber: "101/128", productName: "Galarian Meowth - 101/128"),
        Entry(cardID: "30th-102", groupID: 24722, productID: 716495, printedNumber: "102/128", productName: "Jirachi ex - 102/128"),
        Entry(cardID: "30th-103", groupID: 24722, productID: 716496, printedNumber: "103/128", productName: "Dialga"),
        Entry(cardID: "30th-104", groupID: 24722, productID: 716497, printedNumber: "104/128", productName: "Ferrothorn"),
        Entry(cardID: "30th-105", groupID: 24722, productID: 716498, printedNumber: "105/128", productName: "Solgaleo"),
        Entry(cardID: "30th-106", groupID: 24722, productID: 716499, printedNumber: "106/128", productName: "Zacian"),
        Entry(cardID: "30th-107", groupID: 24722, productID: 716500, printedNumber: "107/128", productName: "Zamazenta"),
        Entry(cardID: "30th-108", groupID: 24722, productID: 716501, printedNumber: "108/128", productName: "Gholdengo - 108/128"),
        Entry(cardID: "30th-109", groupID: 24722, productID: 716502, printedNumber: "109/128", productName: "Salamence ex - 109/128"),
        Entry(cardID: "30th-110", groupID: 24722, productID: 716503, printedNumber: "110/128", productName: "Jangmo-o"),
        Entry(cardID: "30th-111", groupID: 24722, productID: 716504, printedNumber: "111/128", productName: "Hakamo-o"),
        Entry(cardID: "30th-112", groupID: 24722, productID: 716505, printedNumber: "112/128", productName: "Kommo-o - 112/128"),
        Entry(cardID: "30th-113", groupID: 24722, productID: 714356, printedNumber: "113/128", productName: "Meowth - 113/128"),
        Entry(cardID: "30th-114", groupID: 24722, productID: 716506, printedNumber: "114/128", productName: "Kangaskhan"),
        Entry(cardID: "30th-115", groupID: 24722, productID: 716507, printedNumber: "115/128", productName: "Ditto"),
        Entry(cardID: "30th-116", groupID: 24722, productID: 714357, printedNumber: "116/128", productName: "Eevee - 116/128"),
        Entry(cardID: "30th-117", groupID: 24722, productID: 696832, printedNumber: "117/128", productName: "Eevee - 117/128"),
        Entry(cardID: "30th-118", groupID: 24722, productID: 696833, printedNumber: "118/128", productName: "Eevee - 118/128"),
        Entry(cardID: "30th-119", groupID: 24722, productID: 716508, printedNumber: "119/128", productName: "Snorlax"),
        Entry(cardID: "30th-120", groupID: 24722, productID: 716509, printedNumber: "120/128", productName: "Igglybuff"),
        Entry(cardID: "30th-121", groupID: 24722, productID: 716510, printedNumber: "121/128", productName: "Lugia"),
        Entry(cardID: "30th-122", groupID: 24722, productID: 716511, printedNumber: "122/128", productName: "Hisuian Zorua - 122/128"),
        Entry(cardID: "30th-123", groupID: 24722, productID: 716512, printedNumber: "123/128", productName: "Hisuian Zoroark"),
        Entry(cardID: "30th-124", groupID: 24722, productID: 716513, printedNumber: "124/128", productName: "Minior"),
        Entry(cardID: "30th-125", groupID: 24722, productID: 716514, printedNumber: "125/128", productName: "Maushold - 125/128"),
        Entry(cardID: "30th-126", groupID: 24722, productID: 716515, printedNumber: "126/128", productName: "Poke Pad"),
        Entry(cardID: "30th-127", groupID: 24722, productID: 716516, printedNumber: "127/128", productName: "Switch"),
        Entry(cardID: "30th-128", groupID: 24722, productID: 716517, printedNumber: "128/128", productName: "Ultra Ball"),
        Entry(cardID: "30th-129", groupID: 24722, productID: 716218, printedNumber: "129/128", productName: "Alolan Exeggutor - 129/128"),
        Entry(cardID: "30th-130", groupID: 24722, productID: 716219, printedNumber: "130/128", productName: "Moltres - 130/128"),
        Entry(cardID: "30th-131", groupID: 24722, productID: 696683, printedNumber: "131/128", productName: "Lapras - 131/128"),
        Entry(cardID: "30th-132", groupID: 24722, productID: 716220, printedNumber: "132/128", productName: "Articuno - 132/128"),
        Entry(cardID: "30th-133", groupID: 24722, productID: 716221, printedNumber: "133/128", productName: "Zapdos - 133/128"),
        Entry(cardID: "30th-134", groupID: 24722, productID: 716222, printedNumber: "134/128", productName: "Toxtricity - 134/128"),
        Entry(cardID: "30th-135", groupID: 24722, productID: 716223, printedNumber: "135/128", productName: "Morpeko - 135/128"),
        Entry(cardID: "30th-136", groupID: 24722, productID: 696684, printedNumber: "136/128", productName: "Drifloon - 136/128"),
        Entry(cardID: "30th-137", groupID: 24722, productID: 716224, printedNumber: "137/128", productName: "Chandelure - 137/128"),
        Entry(cardID: "30th-138", groupID: 24722, productID: 696685, printedNumber: "138/128", productName: "Lycanroc - 138/128"),
        Entry(cardID: "30th-139", groupID: 24722, productID: 714360, printedNumber: "139/128", productName: "Alolan Meowth - 139/128"),
        Entry(cardID: "30th-140", groupID: 24722, productID: 716225, printedNumber: "140/128", productName: "Scraggy - 140/128"),
        Entry(cardID: "30th-141", groupID: 24722, productID: 716226, printedNumber: "141/128", productName: "Galarian Meowth - 141/128"),
        Entry(cardID: "30th-142", groupID: 24722, productID: 716227, printedNumber: "142/128", productName: "Gholdengo - 142/128"),
        Entry(cardID: "30th-143", groupID: 24722, productID: 717621, printedNumber: "143/128", productName: "Kommo-o - 143/128"),
        Entry(cardID: "30th-144", groupID: 24722, productID: 714358, printedNumber: "144/128", productName: "Meowth - 144/128"),
        Entry(cardID: "30th-145", groupID: 24722, productID: 696686, printedNumber: "145/128", productName: "Hisuian Zorua - 145/128"),
        Entry(cardID: "30th-146", groupID: 24722, productID: 716228, printedNumber: "146/128", productName: "Maushold - 146/128"),
        Entry(cardID: "30th-147", groupID: 24722, productID: 716229, printedNumber: "147/128", productName: "Fuecoco ex - 147/128"),
        Entry(cardID: "30th-148", groupID: 24722, productID: 716230, printedNumber: "148/128", productName: "Greninja ex - 148/128"),
        Entry(cardID: "30th-149", groupID: 24722, productID: 712953, printedNumber: "149/128", productName: "Pikachu ex - 149/128"),
        Entry(cardID: "30th-150", groupID: 24722, productID: 712954, printedNumber: "150/128", productName: "Pikachu ex - 150/128"),
        Entry(cardID: "30th-151", groupID: 24722, productID: 717603, printedNumber: "151/128", productName: "Mewtwo ex - 151/128"),
        Entry(cardID: "30th-152", groupID: 24722, productID: 717605, printedNumber: "152/128", productName: "Mew ex - 152/128"),
        Entry(cardID: "30th-153", groupID: 24722, productID: 716231, printedNumber: "153/128", productName: "Sylveon ex - 153/128"),
        Entry(cardID: "30th-154", groupID: 24722, productID: 717610, printedNumber: "154/128", productName: "Gengar ex - 154/128"),
        Entry(cardID: "30th-155", groupID: 24722, productID: 716232, printedNumber: "155/128", productName: "Jirachi ex - 155/128"),
        Entry(cardID: "30th-156", groupID: 24722, productID: 716233, printedNumber: "156/128", productName: "Salamence ex - 156/128"),
        Entry(cardID: "30th-157", groupID: 24722, productID: 696687, printedNumber: "157/128", productName: "Mewtwo ex - 157/128"),
        Entry(cardID: "30th-158", groupID: 24722, productID: 696688, printedNumber: "158/128", productName: "Mew ex - 158/128"),
        Entry(cardID: "30th-c-001", groupID: 24837, productID: 714372, printedNumber: "4/102", productName: "Charizard"),
        Entry(cardID: "30th-c-002", groupID: 24837, productID: 716156, printedNumber: "5/109", productName: "Delcatty"),
        Entry(cardID: "30th-c-003", groupID: 24837, productID: 716157, printedNumber: "11/113", productName: "Metagross (Delta Species)"),
        Entry(cardID: "30th-c-004", groupID: 24837, productID: 716158, printedNumber: "11/101", productName: "Genesect EX (Team Plasma)"),
        Entry(cardID: "30th-c-005", groupID: 24837, productID: 716159, printedNumber: "18/132", productName: "Misty"),
        Entry(cardID: "30th-c-006", groupID: 24837, productID: 716160, printedNumber: "19/109", productName: "Dark Tyranitar"),
        Entry(cardID: "30th-c-007", groupID: 24837, productID: 716161, printedNumber: "25/111", productName: "Sneasel"),
        Entry(cardID: "30th-c-008", groupID: 24837, productID: 714373, printedNumber: "33/181", productName: "Pikachu & Zekrom GX"),
        Entry(cardID: "30th-c-009", groupID: 24837, productID: 716162, printedNumber: "41/122", productName: "Greninja BREAK"),
        Entry(cardID: "30th-c-010", groupID: 24837, productID: 716163, printedNumber: "43/146", productName: "Uxie"),
        Entry(cardID: "30th-c-011", groupID: 24837, productID: 716191, printedNumber: "47/127", productName: "Crobat G"),
        Entry(cardID: "30th-c-012", groupID: 24837, productID: 716192, printedNumber: "050/185", productName: "Raikou"),
        Entry(cardID: "30th-c-013", groupID: 24837, productID: 716193, printedNumber: "57/111", productName: "Buzzwole GX"),
        Entry(cardID: "30th-c-014", groupID: 24837, productID: 716194, printedNumber: "58/102", productName: "Pikachu"),
        Entry(cardID: "30th-c-015", groupID: 24837, productID: 716195, printedNumber: "69/132", productName: "Erika's Jigglypuff"),
        Entry(cardID: "30th-c-016", groupID: 24837, productID: 716196, printedNumber: "85/124", productName: "Rayquaza EX"),
        Entry(cardID: "30th-c-017", groupID: 24837, productID: 716197, printedNumber: "89/149", productName: "Solgaleo GX"),
        Entry(cardID: "30th-c-018", groupID: 24837, productID: 716198, printedNumber: "94/102", productName: "Gengar (Prime)"),
        Entry(cardID: "30th-c-019", groupID: 24837, productID: 716199, printedNumber: "99/102", productName: "Darkrai & Cresselia Legend (Top)"),
        Entry(cardID: "30th-c-020", groupID: 24837, productID: 716200, printedNumber: "100/102", productName: "Darkrai & Cresselia Legend (Bottom)"),
        Entry(cardID: "30th-c-021", groupID: 24837, productID: 716202, printedNumber: "101/101", productName: "N"),
        Entry(cardID: "30th-c-022", groupID: 24837, productID: 716203, printedNumber: "106/106", productName: "Palkia LV.X"),
        Entry(cardID: "30th-c-023", groupID: 24837, productID: 716204, printedNumber: "106/160", productName: "M Gardevoir EX"),
        Entry(cardID: "30th-c-024", groupID: 24837, productID: 716205, printedNumber: "106/105", productName: "Shining Celebi"),
        Entry(cardID: "30th-c-025", groupID: 24837, productID: 716206, printedNumber: "108/115", productName: "Scizor ex"),
        Entry(cardID: "30th-c-026", groupID: 24837, productID: 716207, printedNumber: "114/264", productName: "Mew VMAX"),
        Entry(cardID: "30th-c-027", groupID: 24837, productID: 716208, printedNumber: "123/172", productName: "Arceus VSTAR"),
        Entry(cardID: "30th-c-028", groupID: 24837, productID: 716209, printedNumber: "138/202", productName: "Zacian V"),
        Entry(cardID: "30th-c-029", groupID: 24837, productID: 714386, printedNumber: "149/147", productName: "Lugia"),
        Entry(cardID: "30th-c-030", groupID: 24837, productID: 716210, printedNumber: "203/193", productName: "Magikarp"),
    ]

    static let entriesByCardID = Dictionary(grouping: entries, by: \.cardID)
    static let byCardID = Dictionary(entries.map { ($0.cardID, $0) }, uniquingKeysWith: { first, _ in first })
    static func entry(cardID: String, variant: PhysicalVariant?, printRun: PokemonPrintRun?) -> Entry? {
        entriesByCardID[cardID]?.first { $0.matches(variant: variant, printRun: printRun) }
    }
    static func groupID(for setID: String) -> Int? {
        switch setID.lowercased() {
        case "30th": return 24722
        case "30th-c": return 24837
        case "mee": return 24461
        default: return nil
        }
    }
}

/// Reviewed secondary catalog rows absent from TCGdex. IDs explicitly name
/// their real provider; never request `mee-013` from a primary provider that
/// has not published it. See publisher/fixtures/mee-reviewed-products.json.
enum PokemonReviewedEnergyCatalog {
    struct UnnumberedPrinting: Decodable, Sendable {
        let providerID: String
        let localID: String
        let name: String
        let finishProducts: [String: Int]

        var isSupplemental: Bool { providerID.hasPrefix("tcgplayer:") }
        var variants: [PhysicalVariant] { [.normal, .holo, .reverse, .waveFoil].filter { finishProducts[$0.id] != nil } }
        var thumbnailURL: URL? { artworkURL(suffix: "_200w.jpg") }
        var imageURL: URL? { artworkURL(suffix: "_in_1000x1000.jpg") }

        private func artworkURL(suffix: String) -> URL? {
            (finishProducts[PhysicalVariant.normal.id] ?? finishProducts[PhysicalVariant.holo.id]).flatMap {
                URL(string: "https://tcgplayer-cdn.tcgplayer.com/product/\($0)\(suffix)")
            }
        }
    }

    struct UnnumberedFamily: Decodable, Sendable {
        let providerSetID: String
        let setName: String
        let setCode: String
        let year: Int
        let officialCount: Int
        let cards: [UnnumberedPrinting]

        var isStandalone: Bool { officialCount == 0 }
        var checklistResource: String { "sets/reviewed-energy-\(year).json" }
    }

    private struct UnnumberedTable: Decodable {
        let schemaVersion: Int
        let families: [UnnumberedFamily]
    }

    static let unnumberedFamilies: [String: UnnumberedFamily] = {
        guard let url = Bundle.main.resourceURL?.appendingPathComponent("PokemonChecklistSnapshot/\(unnumberedResource)"),
              let data = try? Data(contentsOf: url),
              let table = try? JSONDecoder().decode(UnnumberedTable.self, from: data), table.schemaVersion == 1,
              Set(table.families.map(\.providerSetID)).count == table.families.count,
              Set(table.families.map(\.year)).count == table.families.count else { return [:] }
        var printingIDs = Set<String>()
        for family in table.families {
            guard family.officialCount >= 0, !family.setName.isEmpty, !family.setCode.isEmpty, !family.cards.isEmpty,
                  !family.isStandalone || family.providerSetID.hasPrefix("tcgplayer:"),
                  Set(family.cards.map(\.localID)).count == family.cards.count else { return [:] }
            for card in family.cards {
                let normal = card.finishProducts[PhysicalVariant.normal.id]
                let holo = card.finishProducts[PhysicalVariant.holo.id]
                let supportedLanes = family.isStandalone
                    ? Set(card.finishProducts.values).count == 1 && card.finishProducts[PhysicalVariant.waveFoil.id] == nil
                    : normal != nil && normal == card.finishProducts[PhysicalVariant.reverse.id]
                guard printingIDs.insert(card.providerID).inserted, !card.name.isEmpty,
                      let baseProduct = normal ?? holo, supportedLanes,
                      card.finishProducts.values.allSatisfy({ $0 > 0 }),
                      card.variants.count == card.finishProducts.count,
                      card.providerID == (card.isSupplemental ? "tcgplayer:\(baseProduct)" : "\(family.providerSetID)-\(card.localID)")
                else { return [:] }
            }
        }
        return Dictionary(uniqueKeysWithValues: table.families.map { ($0.providerSetID, $0) })
    }()

    private static let unnumberedPrintings = Dictionary(uniqueKeysWithValues: unnumberedFamilies.values.flatMap { family in
        family.cards.map { ($0.providerID, (family, $0)) }
    })

    static let unnumberedResource = "reviewed-unnumbered-energy.json"

    static let standaloneEntries: [PokemonChecklistSnapshotEntry] = unnumberedFamilies.values
        .filter(\.isStandalone).sorted { $0.year < $1.year }.map { family in
            let finishes = family.cards.flatMap(\.variants)
            let standardCount = finishes.filter { PokemonMasterSetDefinition.isPackVariant($0, setProviderID: family.providerSetID) }.count
            let set = CatalogSet(catalogID: .init(game: .pokemon, providerID: family.providerSetID),
                name: family.setName, code: family.setCode, logoURL: nil, symbolURL: nil,
                cardCount: finishes.count, releaseDate: nil, sortRank: 0)
            return PokemonChecklistSnapshotEntry(set: set, providerID: family.providerSetID, officialCount: nil,
                standardSlotCount: standardCount, expandedSlotCount: finishes.count, resource: family.checklistResource)
        }

    static func standaloneChecklist(for entry: PokemonChecklistSnapshotEntry) -> [CatalogCardSummary]? {
        let set = entry.set
        guard let family = unnumberedFamilies[set.providerID], family.isStandalone,
              entry.resource == family.checklistResource else { return nil }
        return family.cards.flatMap { printing in
            slots(printing, from: summary(printing, setID: set.catalogID, setName: set.name, setCode: set.code))
        }
    }

    static func isUnnumbered(providerID: String) -> Bool { unnumberedPrintings[providerID] != nil }

    static func printingYear(providerID: String) -> Int? { unnumberedPrintings[providerID]?.0.year }

    static func unnumberedFamily(year: Int) -> UnnumberedFamily? {
        unnumberedFamilies.values.first { $0.year == year }
    }

    static func unnumberedCard(providerID: String) -> TCGdexCard? {
        guard let (family, printing) = unnumberedPrintings[providerID] else { return nil }
        return TCGdexCard(id: printing.providerID, localId: printing.localID, name: printing.name,
            image: printing.imageURL?.absoluteString, rarity: nil,
            set: .init(id: family.providerSetID, name: family.setName,
                cardCount: .init(total: family.isStandalone ? family.cards.count : family.officialCount, official: family.officialCount)),
            variants: nil, pricing: nil, variantsDetailed: nil, projectedCatalogVariants: printing.variants)
    }

    static func unnumberedPrinting(for card: TCGdexCard) -> UnnumberedPrinting? {
        guard let (family, printing) = unnumberedPrintings[card.id], family.providerSetID == card.set.id,
              family.officialCount == card.set.cardCount.official, printing.localID == card.localId,
              printing.name == card.name else { return nil }
        return printing
    }

    static func projectingUnnumbered(_ summaries: [CatalogCardSummary]) -> [CatalogCardSummary] {
        guard let anchor = summaries.first, anchor.game == .pokemon, anchor.pokemonPrintRun == nil,
              let family = unnumberedFamilies[anchor.setID.providerID], family.setName == anchor.setName
        else { return summaries }
        var emitted = Set<String>()
        let projected = summaries.flatMap { row -> [CatalogCardSummary] in
            guard row.setID == anchor.setID, let (_, printing) = unnumberedPrintings[row.providerID],
                  row.collectorNumber == printing.localID, row.name == printing.name else { return [row] }
            guard emitted.insert(row.providerID).inserted else { return [] }
            return slots(printing, from: row)
        }
        let existing = Set(summaries.map(\.providerID))
        return projected + family.cards.filter { $0.isSupplemental && !existing.contains($0.providerID) }.flatMap { printing in
            slots(printing, from: summary(printing, setID: anchor.setID, setName: anchor.setName, setCode: anchor.setCode))
        }
    }

    private static func slots(_ printing: UnnumberedPrinting, from base: CatalogCardSummary) -> [CatalogCardSummary] {
        PokemonMasterSetDefinition.requiredSlots(for: printing.variants, setProviderID: base.setID.providerID).map { slot in
            var row = base
            row.masterSetVariant = slot.variant
            row.isExpandedMasterSetVariant = slot.isExpanded
            row.isSoleSlotForCard = slot.isSole
            return row
        }
    }

    private static func summary(_ printing: UnnumberedPrinting, setID: CatalogSetID, setName: String, setCode: String) -> CatalogCardSummary {
        CatalogCardSummary(game: .pokemon, providerID: printing.providerID, setID: setID, setName: setName,
            setCode: setCode, name: printing.name, collectorNumber: printing.localID,
            thumbnailURL: printing.thumbnailURL, imageURL: printing.imageURL)
    }

    static var entries: [PokemonTCGCSVMapping.Entry] {
        PokemonTCGCSVMapping.entries.filter { $0.setID == "mee" }
    }

    static func card(setID: String, localID: String) -> TCGdexCard? {
        guard setID.lowercased() == "mee", let entry = entries.first(where: { $0.printedNumber == localID }) else { return nil }
        return card(for: entry)
    }

    static func card(providerID: String) -> TCGdexCard? {
        if unnumberedPrintings[providerID]?.1.isSupplemental == true {
            return unnumberedCard(providerID: providerID)
        }
        return entries.first { $0.cardID == providerID }.map(card(for:))
    }

    private static func card(for entry: PokemonTCGCSVMapping.Entry) -> TCGdexCard {
        TCGdexCard(id: entry.cardID, localId: entry.printedNumber,
            name: entry.productName.components(separatedBy: " - ")[0],
            image: "https://tcgplayer-cdn.tcgplayer.com/product/\(entry.productID)_200w.jpg",
            rarity: "Futuristic Rare",
            set: .init(id: "mee", name: "Mega Evolution Energy", cardCount: .init(total: 16, official: 8)),
            variants: .init(firstEdition: false, holo: true, normal: false, reverse: false, wPromo: false),
            pricing: nil,
            variantsDetailed: [.init(type: "holo", subtype: nil, stamp: ["30th-anniversary"],
                foil: nil, size: nil, variantId: nil, pricing: nil, languages: ["en"], thirdParty: nil)])
    }

    static func addingSummaries(_ summaries: [CatalogCardSummary], set: CatalogSet) -> [CatalogCardSummary] {
        guard set.game == .pokemon, set.providerID == "mee", set.pokemonPrintRun == nil else { return summaries }
        // Preserve every primary row. A future provider backfill is a conflict
        // requiring review, never a reason to rewrite an existing holding ID.
        let existingNumbers = Set(summaries.map(\.collectorNumber))
        return summaries + entries.filter { !existingNumbers.contains($0.printedNumber) }.map { entry in
            let card = card(for: entry)
            return CatalogCardSummary(game: .pokemon, providerID: entry.cardID,
                setID: set.catalogID, setName: set.name, setCode: "MEE", name: card.name,
                collectorNumber: entry.printedNumber, thumbnailURL: card.highImageURL,
                imageURL: card.highImageURL, masterSetVariant: .holo,
                isExpandedMasterSetVariant: false, isSoleSlotForCard: true)
        }
    }
}
