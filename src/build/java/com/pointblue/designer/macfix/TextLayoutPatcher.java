/*
 * Build-time ASM patcher for Designer's bundled SWT cocoa.macosx jar.
 *
 * Backports Eclipse SWT PR #2694 (fix for issue #2621) into the
 * 2017-vintage SWT 3.106.2 that Designer 4.10.x ships. The upstream
 * one-line change in
 *
 *     bundles/org.eclipse.swt/Eclipse SWT/cocoa/org/eclipse/swt/graphics/TextLayout.java
 *
 * is rendered in bytecode as a single ldc2_w of double 2.147483647E9
 * (== 0x7fffffff, used to mean "infinitely wide" for the FULL_SELECTION
 * trailing fill rect) inside the
 *
 *     draw(GC, int, int, int, int, Color, Color, int)V
 *
 * method of org.eclipse.swt.graphics.TextLayout. macOS Tahoe 26.1's
 * NSBezierPath.appendBezierPathWithRect silently rejects rect widths
 * that large, so the trailing fill never paints; the visible result is
 * that selection highlight clips to one line. The underlying selection
 * state is correct -- only the rendering is broken.
 *
 * Upstream's replacement is OS.MAX_TEXT_CONTAINER_SIZE = 0.5e7f
 * (5_000_000). We inline that literal -- still off the right edge of
 * any reasonable display, but well below the value macOS 26.1 rejects.
 *
 * The double constant 2.147483647E9 also appears in
 *   org/eclipse/swt/widgets/Display
 * for an unrelated overflow-normalization loop. This patcher targets
 * the TextLayout class ONLY, and inside it only the targeted method
 * signature. Display is left alone.
 *
 * Signed-jar handling: the SWT cocoa fragment is signed (META-INF/
 * ECLIPSE_.SF, ECLIPSE_.RSA, per-entry SHA-256-Digest lines in
 * MANIFEST.MF). Modifying class bytes invalidates the signature.
 * The output jar strips the signature files, drops the per-entry
 * manifest sections, and removes signer-added Digest headers from
 * the main manifest section. Equinox loads unsigned local fragments
 * with at most a log warning -- no enforcement on plugin/ folder.
 *
 * Usage:
 *     java -cp <asm>:<asm-tree>:<this> \
 *         com.pointblue.designer.macfix.TextLayoutPatcher \
 *         <inputSwtJar> <outputSwtJar>
 *
 * Exit codes:
 *     0   success
 *     2   bad args
 *     3   target class not in input jar
 *     4   target LDC constant not found (wrong SWT version)
 */
package com.pointblue.designer.macfix;

import org.objectweb.asm.ClassReader;
import org.objectweb.asm.ClassVisitor;
import org.objectweb.asm.ClassWriter;
import org.objectweb.asm.MethodVisitor;
import org.objectweb.asm.Opcodes;

import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;
import java.util.Enumeration;
import java.util.jar.JarEntry;
import java.util.jar.JarFile;
import java.util.jar.JarOutputStream;

public final class TextLayoutPatcher {

    static final String TARGET_CLASS    = "org/eclipse/swt/graphics/TextLayout";
    static final String TARGET_CLASS_FILE = TARGET_CLASS + ".class";
    static final String TARGET_METHOD   = "draw";
    static final String TARGET_DESC     =
            "(Lorg/eclipse/swt/graphics/GC;IIIILorg/eclipse/swt/graphics/Color;Lorg/eclipse/swt/graphics/Color;I)V";

    // The buggy value the upstream fix replaces.
    static final double BUGGY_CONSTANT  = 2.147483647E9;          // 0x7fffffff
    // OS.MAX_TEXT_CONTAINER_SIZE in modern SWT.
    static final double FIXED_CONSTANT  = 5_000_000.0;            // 0.5e7

    public static void main(String[] args) throws IOException {
        if (args.length != 2) {
            System.err.println("Usage: TextLayoutPatcher <input.jar> <output.jar>");
            System.exit(2);
        }
        File in  = new File(args[0]);
        File out = new File(args[1]);

        boolean classFound = false;
        boolean classPatched = false;
        int signaturesDropped = 0;
        int entriesCopied = 0;

        try (JarFile jar = new JarFile(in);
             JarOutputStream jos = new JarOutputStream(new FileOutputStream(out))) {
            Enumeration<JarEntry> entries = jar.entries();
            while (entries.hasMoreElements()) {
                JarEntry entry = entries.nextElement();
                String name = entry.getName();

                // Drop signature blocks. They become invalid once we mutate any class.
                if (name.startsWith("META-INF/")
                        && (name.endsWith(".SF") || name.endsWith(".RSA")
                                || name.endsWith(".DSA") || name.endsWith(".EC"))) {
                    System.out.println("Dropping signature: " + name);
                    signaturesDropped++;
                    continue;
                }

                // Read entry bytes.
                byte[] data;
                try (InputStream is = jar.getInputStream(entry)) {
                    ByteArrayOutputStream baos = new ByteArrayOutputStream(
                            entry.getSize() > 0 ? (int) entry.getSize() : 4096);
                    byte[] buf = new byte[8192];
                    int n;
                    while ((n = is.read(buf)) >= 0) {
                        baos.write(buf, 0, n);
                    }
                    data = baos.toByteArray();
                }

                if (name.equals(TARGET_CLASS_FILE)) {
                    classFound = true;
                    byte[] before = data;
                    data = patchTextLayout(data);
                    classPatched = !java.util.Arrays.equals(before, data);
                    System.out.println(classPatched
                            ? "Patched " + name
                            : "WARN: target class read but no LDC matched -- output unchanged");
                } else if (name.equals("META-INF/MANIFEST.MF")) {
                    data = stripSignedManifest(data);
                }

                JarEntry copy = new JarEntry(name);
                // Preserve directories; they're zero-byte entries.
                if (entry.getTime() >= 0) {
                    copy.setTime(entry.getTime());
                }
                jos.putNextEntry(copy);
                jos.write(data);
                jos.closeEntry();
                entriesCopied++;
            }
        }

        if (!classFound) {
            System.err.println("ERROR: " + TARGET_CLASS_FILE + " not present in " + in);
            System.exit(3);
        }
        if (!classPatched) {
            System.err.println("ERROR: target LDC constant " + BUGGY_CONSTANT
                    + " not found in " + TARGET_CLASS + "." + TARGET_METHOD
                    + ". Wrong SWT version, or jar already patched.");
            System.exit(4);
        }
        System.out.println("Done. Wrote " + out);
        System.out.println("  entries copied: " + entriesCopied);
        System.out.println("  signature files dropped: " + signaturesDropped);
    }

    /**
     * Visit the target class, rewrite the single ldc2_w of
     * {@link #BUGGY_CONSTANT} inside {@link #TARGET_METHOD}/{@link #TARGET_DESC}
     * to push {@link #FIXED_CONSTANT} instead. Every other instruction,
     * including identical-valued LDCs in other methods, is left alone.
     */
    static byte[] patchTextLayout(byte[] in) {
        ClassReader cr = new ClassReader(in);
        // No frame computation needed -- we only swap one LDC operand.
        ClassWriter cw = new ClassWriter(0);
        cr.accept(new ClassVisitor(Opcodes.ASM9, cw) {
            @Override
            public MethodVisitor visitMethod(int access, String name, String desc,
                                             String signature, String[] exceptions) {
                MethodVisitor mv = super.visitMethod(access, name, desc, signature, exceptions);
                if (TARGET_METHOD.equals(name) && TARGET_DESC.equals(desc)) {
                    return new MethodVisitor(Opcodes.ASM9, mv) {
                        @Override
                        public void visitLdcInsn(Object value) {
                            if (value instanceof Double
                                    && Double.compare((Double) value, BUGGY_CONSTANT) == 0) {
                                System.out.println("  ldc2_w " + BUGGY_CONSTANT
                                        + " -> " + FIXED_CONSTANT);
                                super.visitLdcInsn(Double.valueOf(FIXED_CONSTANT));
                            } else {
                                super.visitLdcInsn(value);
                            }
                        }
                    };
                }
                return mv;
            }
        }, 0);
        return cw.toByteArray();
    }

    /**
     * Rewrite MANIFEST.MF to remove signer artefacts:
     *
     *   - Drop every per-entry section (those after the first blank-line
     *     separator). Their only content in a signed Eclipse fragment is
     *     "Name: ..." + "SHA-256-Digest: ...", which has no semantic value
     *     once we've dropped the signature files.
     *   - Within the main section, drop lines that start with
     *     "SHA-256-Digest-Manifest" or any other "*-Digest-*" header the
     *     signer injected.
     *
     * Preserves CRLF line endings and the long-line continuation format
     * OSGi headers use ("\r\n " for soft wraps).
     */
    static byte[] stripSignedManifest(byte[] data) {
        // Split into raw lines preserving CRLF. The manifest grammar uses
        // CRLF (or LF) line endings; sections are separated by an empty line.
        String text = new String(data, StandardCharsets.UTF_8);
        // Normalize line endings for split, but emit CRLF on output.
        String[] lines = text.split("\r\n|\n|\r", -1);

        StringBuilder out = new StringBuilder(data.length);
        boolean inMainSection = true;
        boolean lastWasBlank = false;

        for (String line : lines) {
            if (line.isEmpty()) {
                // Blank line ends a section. After the first one, we're past
                // the main attributes and into per-entry sections, which we
                // discard wholesale.
                if (inMainSection && !lastWasBlank) {
                    out.append("\r\n");
                    inMainSection = false;
                }
                lastWasBlank = true;
                continue;
            }
            lastWasBlank = false;
            if (!inMainSection) {
                continue;       // skip per-entry sections entirely
            }
            // Continuation lines start with a single space; preserve them.
            // Drop signer-added digest headers in the main section.
            String trimmed = line.startsWith(" ") ? line.substring(1) : line;
            String upper = trimmed.toUpperCase(java.util.Locale.ROOT);
            if (upper.startsWith("SHA-") && upper.contains("DIGEST")) {
                continue;
            }
            out.append(line).append("\r\n");
        }
        // Manifest must end with a blank line per the JAR spec.
        if (!out.toString().endsWith("\r\n\r\n")) {
            out.append("\r\n");
        }
        return out.toString().getBytes(StandardCharsets.UTF_8);
    }

    private TextLayoutPatcher() {}
}
