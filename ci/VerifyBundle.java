import java.io.File;
import java.io.OutputStream;
import java.security.MessageDigest;
import java.util.HexFormat;
import java.util.Locale;
import java.util.jar.JarFile;

// jarsigner alone can exit successfully for a completely unsigned file.
// Check the signer of each payload entry, including the base manifest.
class VerifyBundle {
    public static void main(String[] args) throws Exception {
        String expected = args[1];
        MessageDigest sha256 = MessageDigest.getInstance("SHA-256");
        try (JarFile jar = new JarFile(new File(args[0]), true)) {
            for (String required : new String[]{"BundleConfig.pb", "base/manifest/AndroidManifest.xml", "base/dex/classes.dex"}) {
                if (jar.getJarEntry(required) == null) {
                    throw new SecurityException("Missing bundle entry " + required);
                }
            }
            int checked = 0;
            var entries = jar.entries();
            while (entries.hasMoreElements()) {
                var entry = entries.nextElement();
                String name = entry.getName().toUpperCase(Locale.ROOT);
                if (entry.isDirectory() || name.matches("META-INF/(MANIFEST[.]MF|[^/]+[.](SF|RSA|DSA|EC))")) {
                    continue;
                }
                // JAR verification completes only when the entry has been read in full.
                try (var stream = jar.getInputStream(entry)) {
                    stream.transferTo(OutputStream.nullOutputStream());
                }
                var signers = entry.getCodeSigners();
                if (signers == null || signers.length != 1) {
                    throw new SecurityException("Expected one signer for " + entry.getName());
                }
                var cert = signers[0].getSignerCertPath().getCertificates().get(0);
                String actual = HexFormat.of().formatHex(sha256.digest(cert.getEncoded()));
                if (!expected.equalsIgnoreCase(actual)) {
                    throw new SecurityException("Unexpected certificate for " + entry.getName());
                }
                checked++;
            }
            if (checked == 0) throw new SecurityException("Empty bundle");
            System.out.printf("Verified %d entries with SHA-256 certificate %s%n", checked, expected);
        }
    }
}
