import Foundation

/// Public list prices. All cached on disk (7 days; Spot 1 hour). Never hardcoded: unavailable => nil.
enum Pricing {
    static let week: TimeInterval = 7 * 86400

    // MARK: AWS (Price List API via aws CLI; Spot via DescribeSpotPriceHistory)
    private static func awsProducts(_ profile: String?, _ service: String, _ filters: [String: String]) throws -> [J] {
        var args = ["pricing", "get-products", "--service-code", service, "--region", "us-east-1", "--output", "json", "--max-items", "100", "--filters"]
        args += filters.map { "Type=TERM_MATCH,Field=\($0.key),Value=\($0.value)" }
        if let profile { args += ["--profile", profile] }
        let r = asJ(try Shell.json(.aws, args, timeout: 60))
        return (r["PriceList"] as? [String] ?? []).compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? J }
    }

    private static func onDemandDims(_ p: J) -> [(unit: String, usd: Double, usage: String)] {
        let usage = p.d("product").d("attributes").s("usagetype") ?? ""
        var out: [(String, Double, String)] = []
        for (_, term) in p.d("terms").d("OnDemand") {
            for (_, dim) in asJ(term).d("priceDimensions") {
                let d = asJ(dim)
                if let usd = d.d("pricePerUnit").n("USD") { out.append((d.s("unit") ?? "", usd, usage)) }
            }
        }
        return out
    }

    static func awsOnDemand(_ profile: String?, region: String, type: String) -> Double? {
        (try? DiskCache.shared.fetch("aws-od-\(region)-\(type)", maxAge: week) {
            let prods = try awsProducts(profile, "AmazonEC2", ["instanceType": type, "regionCode": region, "operatingSystem": "Linux",
                                                              "tenancy": "Shared", "preInstalledSw": "NA", "capacitystatus": "Used",
                                                              "licenseModel": "No License required"])
            return prods.flatMap(onDemandDims).first { $0.unit == "Hrs" && $0.usd > 0 }?.usd
        }) as? Double
    }

    static func awsSpot(_ profile: String?, region: String, az: String?, type: String) -> Double? {
        (try? DiskCache.shared.fetch("aws-spot-\(profile ?? "default")-\(az ?? region)-\(type)", maxAge: 3600) {
            var args = ["ec2", "describe-spot-price-history", "--instance-types", type, "--product-descriptions", "Linux/UNIX",
                        "--start-time", isoParser.string(from: Date().addingTimeInterval(-3 * 3600)), "--region", region, "--output", "json"]
            if let az { args += ["--availability-zone", az] }
            if let profile { args += ["--profile", profile] }
            let h = asJ(try Shell.json(.aws, args, timeout: 40)).a("SpotPriceHistory")
            let latest = h.max { ($0.s("Timestamp") ?? "") < ($1.s("Timestamp") ?? "") }
            return latest?.n("SpotPrice")
        }) as? Double
    }

    static func awsEBS(_ profile: String?, region: String, volumeType: String) -> Double? {
        (try? DiskCache.shared.fetch("aws-ebs-\(region)-\(volumeType)", maxAge: week) {
            try awsProducts(profile, "AmazonEC2", ["productFamily": "Storage", "regionCode": region, "volumeApiName": volumeType])
                .flatMap(onDemandDims).first { $0.unit == "GB-Mo" }?.usd
        }) as? Double
    }

    static func awsNAT(_ profile: String?, region: String) -> Double? {
        (try? DiskCache.shared.fetch("aws-nat-\(region)", maxAge: week) {
            try awsProducts(profile, "AmazonEC2", ["productFamily": "NAT Gateway", "regionCode": region]).flatMap(onDemandDims)
                .first { $0.unit == "Hrs" && $0.usage.range(of: "(^|-)NatGateway-Hours$", options: .regularExpression) != nil }?.usd
        }) as? Double
    }

    static func awsIPv4(_ profile: String?, region: String) -> Double? {
        (try? DiskCache.shared.fetch("aws-ipv4-\(region)", maxAge: week) {
            try awsProducts(profile, "AmazonVPC", ["regionCode": region, "group": "VPCPublicIPv4Address"]).flatMap(onDemandDims)
                .first { $0.unit == "Hrs" }?.usd
        }) as? Double
    }

    static func awsEKS(_ profile: String?, region: String) -> Double? {
        (try? DiskCache.shared.fetch("aws-eks-\(region)", maxAge: week) {
            try awsProducts(profile, "AmazonEKS", ["regionCode": region, "operation": "CreateOperation"]).flatMap(onDemandDims)
                .first { $0.usage.hasSuffix("AmazonEKS-Hours:perCluster") }?.usd
        }) as? Double
    }

    static func awsLB(_ profile: String?, region: String, type: String) -> Double? {
        let fam = ["application": "Load Balancer-Application", "network": "Load Balancer-Network", "gateway": "Load Balancer-Gateway"][type] ?? "Load Balancer"
        return (try? DiskCache.shared.fetch("aws-lb-\(region)-\(type)", maxAge: week) {
            try awsProducts(profile, "AmazonEC2", ["productFamily": fam, "regionCode": region]).flatMap(onDemandDims)
                .first { $0.unit == "Hrs" && $0.usage.hasSuffix("LoadBalancerUsage") }?.usd
        }) as? Double
    }

    // MARK: Azure (public Retail Prices API – no auth)
    private static func azureItems(_ filter: String) throws -> [J] {
        var comps = URLComponents(string: "https://prices.azure.com/api/retail/prices")!
        comps.queryItems = [URLQueryItem(name: "$filter", value: filter)]
        var url = comps.url!
        var out: [J] = []
        for _ in 0..<5 {
            let r = try HTTP.getJSON(url)
            out += r.a("Items")
            guard let next = r.s("NextPageLink"), let u = URL(string: next) else { break }
            url = u
        }
        return out
    }

    /// Linux pay-as-you-go hourly price for an Azure VM size. `spot` selects the Spot meter.
    static func azureVM(region: String, size: String, spot: Bool) -> Double? {
        (try? DiskCache.shared.fetch("az-vm-\(region)-\(size)-\(spot)", maxAge: spot ? 3600 : week) {
            let items = try azureItems("serviceName eq 'Virtual Machines' and armRegionName eq '\(region)' and armSkuName eq '\(size)' and priceType eq 'Consumption'")
            let linux = items.filter {
                let pn = $0.s("productName") ?? "", sn = $0.s("skuName") ?? ""
                return !pn.contains("Windows") && !sn.contains("Low Priority") && ($0.s("unitOfMeasure") ?? "").contains("Hour")
            }
            let pick = linux.filter { ($0.s("skuName") ?? "").contains("Spot") == spot }
            return pick.compactMap { $0.n("retailPrice") }.filter { $0 > 0 }.min()
        }) as? Double
    }

    /// Monthly price of a managed disk (by SKU and size tier).
    static func azureDisk(region: String, sku: String, sizeGB: Double) -> Double? {
        let tiers: [(Double, String)] = [(4, "1"), (8, "2"), (16, "3"), (32, "4"), (64, "6"), (128, "10"), (256, "15"), (512, "20"),
                                         (1024, "30"), (2048, "40"), (4096, "50"), (8192, "60"), (16384, "70"), (32767, "80")]
        guard let t = tiers.first(where: { sizeGB <= $0.0 })?.1 else { return nil }
        let prefix: String, product: String
        switch sku {
        case let s where s.hasPrefix("Premium"): prefix = "P"; product = "Premium SSD Managed Disks"
        case let s where s.hasPrefix("StandardSSD"): prefix = "E"; product = "Standard SSD Managed Disks"
        case let s where s.hasPrefix("Standard"): prefix = "S"; product = "Standard HDD Managed Disks"
        default: return nil
        }
        let redund = sku.hasSuffix("ZRS") ? "ZRS" : "LRS"
        let skuName = "\(prefix)\(t) \(redund)"
        return (try? DiskCache.shared.fetch("az-disk-\(region)-\(skuName)", maxAge: week) {
            let items = try azureItems("serviceName eq 'Storage' and armRegionName eq '\(region)' and skuName eq '\(skuName)' and productName eq '\(product)' and priceType eq 'Consumption'")
            return items.first { ($0.s("meterName") ?? "").hasSuffix("Disk") && ($0.s("unitOfMeasure") ?? "").contains("Month") }?.n("retailPrice")
        }) as? Double
    }

    static func azurePublicIP(region: String) -> Double? {
        (try? DiskCache.shared.fetch("az-pip-\(region)", maxAge: week) {
            let items = try azureItems("serviceName eq 'Virtual Network' and armRegionName eq '\(region)' and productName eq 'IP Addresses' and priceType eq 'Consumption'")
            return items.first { ($0.s("meterName") ?? "").contains("Static Public IP") && ($0.s("skuName") ?? "") == "Standard" }?.n("retailPrice")
        }) as? Double
    }

    static func azureNAT(region: String) -> Double? {
        (try? DiskCache.shared.fetch("az-nat-\(region)", maxAge: week) {
            let items = try azureItems("serviceName eq 'NAT Gateway' and armRegionName eq '\(region)' and priceType eq 'Consumption'")
            return items.first { ($0.s("unitOfMeasure") ?? "").contains("Hour") }?.n("retailPrice")
        }) as? Double
    }

    // MARK: GCP (Cloud Billing Catalog API with the gcloud user token)
    /// Compressed SKU table: description -> [region: usd per unit]. Fetched once a week.
    static func gcpSkus() throws -> [String: [String: Double]] {
        if let cached = DiskCache.shared.get("gcp-compute-skus", maxAge: week) as? [String: [String: Double]] { return cached }
        let token = try Shell.string(.gcloud, ["auth", "print-access-token"])
        var table: [String: [String: Double]] = [:]
        var pageToken: String? = nil
        repeat {
            var comps = URLComponents(string: "https://cloudbilling.googleapis.com/v1/services/6F81-5844-456A/skus")!
            comps.queryItems = [URLQueryItem(name: "pageSize", value: "5000"), URLQueryItem(name: "currencyCode", value: "USD")]
            if let pageToken { comps.queryItems?.append(URLQueryItem(name: "pageToken", value: pageToken)) }
            let r = try HTTP.getJSON(comps.url!, bearer: token, timeout: 60)
            for sku in r.a("skus") {
                guard let desc = sku.s("description"),
                      desc.contains("Instance Core") || desc.contains("Instance Ram") || desc.contains("PD Capacity") ||
                      desc.contains("Static Ip") || desc.contains("External IP") || desc.contains("Cloud NAT") else { continue }
                guard let pe = sku.a("pricingInfo").first?.d("pricingExpression"), let rate = pe.a("tieredRates").last?.d("unitPrice") else { continue }
                let usd = (rate.n("units") ?? 0) + (rate.n("nanos") ?? 0) / 1e9
                for reg in sku.strs("serviceRegions") { table[desc, default: [:]][reg] = usd }
            }
            pageToken = r.s("nextPageToken").flatMap { $0.isEmpty ? nil : $0 }
        } while pageToken != nil
        DiskCache.shared.put("gcp-compute-skus", table)
        return table
    }

    private static let gcpFamily: [String: (core: String, ram: String)] = [
        "e2": ("E2 Instance Core", "E2 Instance Ram"),
        "n1": ("N1 Predefined Instance Core", "N1 Predefined Instance Ram"),
        "n2": ("N2 Instance Core", "N2 Instance Ram"),
        "n2d": ("N2D AMD Instance Core", "N2D AMD Instance Ram"),
        "t2d": ("T2D AMD Instance Core", "T2D AMD Instance Ram"),
        "c2": ("Compute optimized Core", "Compute optimized Ram"),
        "c2d": ("C2D AMD Instance Core", "C2D AMD Instance Ram"),
        "c3": ("C3 Instance Core", "C3 Instance Ram"),
        "n4": ("N4 Instance Core", "N4 Instance Ram"),
        "c4": ("C4 Instance Core", "C4 Instance Ram"),
    ]

    /// Hourly price of a GCE machine = vCPU × core rate + GiB × RAM rate (custom/shared-core types are not priced).
    static func gcpMachine(type: String, region: String, vcpu: Double, memGiB: Double, spot: Bool) -> Double? {
        let fam = String(type.split(separator: "-").first ?? "")
        guard let f = gcpFamily[fam], let skus = try? gcpSkus() else { return nil }
        func rate(_ base: String) -> Double? {
            let candidates = skus.filter { k, _ in
                let isSpot = k.hasPrefix("Spot Preemptible") || k.hasPrefix("Preemptible")
                return isSpot == spot && k.contains(base) && !k.contains("Custom") && !k.contains("Sole Tenancy") && !k.contains("Commitment")
            }
            return candidates.compactMap { $0.value[region] }.min()
        }
        guard let c = rate(f.core), let r = rate(f.ram) else { return nil }
        // Shared-core E2 types are billed for a fraction of a vCPU.
        let billedVCPU = ["e2-micro": 0.25, "e2-small": 0.5, "e2-medium": 1.0][type] ?? vcpu
        return billedVCPU * c + memGiB * r
    }

    static func gcpDisk(type: String, region: String) -> Double? {
        let desc = ["pd-standard": "Storage PD Capacity", "pd-ssd": "SSD backed PD Capacity", "pd-balanced": "Balanced PD Capacity"][type]
        guard let desc, let skus = try? gcpSkus() else { return nil }
        return skus.filter { $0.key.hasPrefix(desc) && !$0.key.contains("Regional") }.compactMap { $0.value[region] }.min()
    }

    static func gcpStaticIP(region: String, inUse: Bool) -> Double? {
        guard let skus = try? gcpSkus() else { return nil }
        let key = inUse ? "External IP Charge on a Standard VM" : "Static Ip Charge"
        return skus.filter { $0.key.hasPrefix(key) }.compactMap { $0.value[region] ?? $0.value["global"] }.min()
    }
}
