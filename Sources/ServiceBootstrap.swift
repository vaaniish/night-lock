import Foundation
import Security

enum ServiceBootstrap {
    enum Requirement: Equatable {
        case ready, moveToApplications, install, update
    }

    enum Outcome: Equatable {
        case completed, canceled, pauseRequired, failed
    }

    private struct Response: Decodable {
        enum Action: String, Decodable { case installed, updated, current }
        let ok: Bool
        let action: Action?
        let error: String?
    }

    private static let applicationsPath = "/Applications/NightLock.app"
    private static let cancellation = "nightlock_setup_canceled"

    static func isInApplications(_ bundle: URL) -> Bool {
        bundle.standardizedFileURL.path == applicationsPath
            && bundle.resolvingSymlinksInPath().path == applicationsPath
    }

    static func requirement() -> Requirement {
        guard Bundle.main.object(forInfoDictionaryKey: "NightLockServiceBootstrap") as? Bool == true else { return .ready }
        guard isInApplications(Bundle.main.bundleURL) else { return .moveToApplications }
        let files = FileManager.default
        guard files.fileExists(atPath: installPath) else { return .install }
        let runtimeFiles = ["core.py", "daemon.py", "manage.py", "runtime.py", "schedule_plan.py"]
        guard runtimeFiles.allSatisfy({ files.isReadableFile(atPath: installPath + "/" + $0) }),
              files.isExecutableFile(atPath: installedPython),
              files.isReadableFile(atPath: "/Library/LaunchDaemons/local.nightlock.daemon.plist"),
              files.isReadableFile(atPath: "/Library/LaunchAgents/local.nightlock.agent.plist"),
              (try? loadConfiguration()) != nil, marker() != nil,
              let currentHash = runningCodeHash(),
              installedAppMatches(currentHash) else { return .update }
        return .ready
    }

    static func runningCodeHash() -> String? {
        var running: SecCode?
        var executable: SecStaticCode?
        guard SecCodeCopySelf([], &running) == errSecSuccess, let running,
              SecCodeCopyStaticCode(running, [], &executable) == errSecSuccess, let executable,
              let hash = codeHash(executable) else { return nil }
        // The metadata can come from disk. Validate the hash against the running process.
        var expected: SecRequirement?
        let expression = "identifier \"local.nightlock.app\" and cdhash H\"\(hash)\""
        guard SecRequirementCreateWithString(expression as CFString, [], &expected) == errSecSuccess,
              let expected, SecCodeCheckValidity(running, [], expected) == errSecSuccess else { return nil }
        return hash
    }

    private static func installedAppMatches(_ expected: String) -> Bool {
        let app = URL(fileURLWithPath: installPath + "/NightLock.app", isDirectory: true)
        var installed: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &installed) == errSecSuccess,
              let installed, codeHash(installed) == expected else { return false }
        return SecStaticCodeCheckValidity(installed, SecCSFlags(rawValue: kSecCSStrictValidate), nil) == errSecSuccess
    }

    private static func codeHash(_ code: SecStaticCode) -> String? {
        var signing: CFDictionary?
        guard SecCodeCopySigningInformation(code, [], &signing) == errSecSuccess,
              let info = signing as? [String: Any],
              let hash = info[kSecCodeInfoUnique as String] as? Data, hash.count == 20 else { return nil }
        return hash.map { String(format: "%02x", $0) }.joined()
    }

    static func run(_ requirement: Requirement, completion: @escaping (Outcome) -> Void) {
        let prompt: String
        switch requirement {
        case .install: prompt = L10n.text("serviceSetupInstallPrompt")
        case .update: prompt = L10n.text("serviceSetupUpdatePrompt")
        case .ready, .moveToApplications: completion(.failed); return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let result = authorize(prompt: prompt)
            DispatchQueue.main.async { completion(result) }
        }
    }

    static func outcome(from output: Data) -> Outcome {
        if String(decoding: output, as: UTF8.self).trimmingCharacters(in: .newlines) == cancellation {
            return .canceled
        }
        guard let reply = try? JSONDecoder().decode(Response.self, from: output) else { return .failed }
        if reply.ok, reply.action != nil { return .completed }
        if !reply.ok, reply.error == "pause_required" { return .pauseRequired }
        return .failed
    }

    private static func authorize(prompt: String) -> Outcome {
        let uid = getuid()
        guard uid >= 500, isInApplications(Bundle.main.bundleURL), let expected = runningCodeHash() else { return .failed }
        let args = ["nightlock-setup", applicationsPath, expected, String(uid)]
        let command = "/usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /bin/sh -eu -c "
            + ([stageScript] + args).map(DashboardController.shellQuote).joined(separator: " ")
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", authorizationScript, "--", command, prompt]
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return process.terminationStatus == 0 ? outcome(from: data) : .failed
        } catch { return .failed }
    }

    private static let authorizationScript = """
    on run argv
        try
            return do shell script (item 1 of argv) with prompt (item 2 of argv) with administrator privileges
        on error messageText number errorNumber
            if errorNumber is -128 then return "\(cancellation)"
            error messageText number errorNumber
        end try
    end run
    """

    // Keep the entire copied bundle behind a root-only parent while checking its seal and running the bootstrap.
    private static let stageScript = #"""
    source=$1
    expected=$2
    target_uid=$3
    [ -d "$source" ]
    [ ! -L "$source" ]
    umask 077
    stage=$(/usr/bin/mktemp -d /private/var/tmp/nightlock-setup.XXXXXXXXXX)
    trap '/bin/rm -rf -- "$stage"' EXIT
    trap 'exit 1' HUP INT TERM
    cd "$stage"
    staged="$stage/NightLock.app"
    /usr/bin/ditto -X --noacl --noextattr --norsrc --noqtn --nopersistRootless "$source" "$staged"
    /usr/bin/codesign --verify --strict --test-requirement "=identifier \"local.nightlock.app\" and cdhash H\"$expected\"" "$staged"
    service="$staged/Contents/Resources/Service"
    python=$(/usr/bin/readlink -f "$service/python/bin/python3")
    bootstrap=$(/usr/bin/readlink -f "$service/bootstrap.py")
    case "$python" in "$service/python/"*) ;; *) exit 1 ;; esac
    [ "$bootstrap" = "$service/bootstrap.py" ]
    [ -f "$bootstrap" ]
    [ -f "$python" ]
    [ -x "$python" ]
    status=0
    response=$("$python" -IB "$bootstrap" "$target_uid") || status=$?
    [ "$status" -le 1 ]
    [ -n "$response" ]
    /usr/bin/printf '%s\n' "$response"
    """#
}
