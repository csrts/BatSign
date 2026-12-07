//
//  Storage+Certificate.swift
//  Feather
//
//  Created by samara on 16.04.2025.
//

import CoreData
import UIKit.UIImpactFeedbackGenerator
import ZsignSwift

// MARK: - Class extension: certificate
extension Storage {
	func addCertificate(
		uuid: String,
		password: String? = nil,
		nickname: String? = nil,
		ppq: Bool = false,
		expiration: Date,
		isDefault: Bool = false,
		completion: @escaping (Error?) -> Void
		) {
		var saveError: Error?
		perform {
			let new = CertificatePair(context: self.context)
			new.uuid = uuid
			new.date = Date()
			new.password = password
			new.ppQCheck = ppq
			new.expiration = expiration
			new.nickname = nickname
			new.isDefault = isDefault
			saveError = self.saveContext()
			if saveError != nil {
				self.context.delete(new)
			} else {
				// Only start async work for a certificate that actually exists in
				// the store. Otherwise the callback can retain a deleted object and
				// later try to save it after the insert failed.
				self.revokagedCertificate(for: new)
			}
		} then: {
			UIImpactFeedbackGenerator(style: .light).impactOccurred()
			completion(saveError)
		}
	}

	func deleteCertificate(for cert: CertificatePair) {
		if let url = getUuidDirectory(for: cert) {
			try? FileManager.default.removeItem(at: url)
		}
		context.delete(cert)
		saveContext()
	}
	
	func getCertificate(for index: Int) -> CertificatePair? {
		let fetchRequest: NSFetchRequest<CertificatePair> = CertificatePair.fetchRequest()
		fetchRequest.sortDescriptors = [NSSortDescriptor(keyPath: \CertificatePair.date, ascending: false)]

		guard
			let results = try? context.fetch(fetchRequest),
			index >= 0 && index < results.count
		else {
			return nil
		}
		
		return results[index]
	}
	
	func revokagedCertificate(for cert: CertificatePair) {
		guard !cert.revoked else { return }
		
		// Values are read here, on the caller's (main) queue; the check itself —
		// PKCS#12 decode with the legacy KDF plus CMS parsing — used to run
		// synchronously on main for every certificate, and now runs detached.
		let provisionPath = Storage.shared.getFile(.provision, from: cert)?.path ?? ""
		let p12Path = Storage.shared.getFile(.certificate, from: cert)?.path ?? ""
		let password = cert.password ?? ""
		let objectID = cert.objectID

		Task.detached(priority: .utility) {
			Zsign.checkRevokage(
				provisionPath: provisionPath,
				p12Path: p12Path,
				p12Password: password
			) { (status, _, _) in
				if status == 1 {
					DispatchQueue.main.async {
						guard
							let current = try? self.context.existingObject(with: objectID) as? CertificatePair,
							!current.isDeleted
						else {
							return
						}
						current.revoked = true
						self.saveContext()
					}
				}
			}
		}
	}
	
	enum FileRequest: String {
		case certificate = "p12"
		case provision = "mobileprovision"
	}
	
	func getFile(_ type: FileRequest, from cert: CertificatePair) -> URL? {
		guard let url = getUuidDirectory(for: cert) else {
			return nil
		}
		
		return FileManager.default.getPath(in: url, for: type.rawValue)
	}
	
	func getProvisionFileDecoded(for cert: CertificatePair) -> Certificate? {
		guard let url = getFile(.provision, from: cert) else {
			return nil
		}
		
		let read = CertificateReader(url)
		return read.decoded
	}
	
	func getUuidDirectory(for cert: CertificatePair) -> URL? {
		guard let uuid = cert.uuid else {
			return nil
		}
		
		return FileManager.default.certificates(uuid)
	}
	
	func getAllCertificates() -> [CertificatePair] {
		let fetchRequest: NSFetchRequest<CertificatePair> = CertificatePair.fetchRequest()
		fetchRequest.sortDescriptors = [NSSortDescriptor(keyPath: \CertificatePair.date, ascending: false)]
		return (try? context.fetch(fetchRequest)) ?? []
	}
}
