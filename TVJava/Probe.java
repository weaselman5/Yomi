public final class Probe {
    public static String run() throws Exception {
        var hash = java.security.MessageDigest.getInstance("SHA-256");
        String actual = java.util.HexFormat.of().formatHex(hash.digest("abc".getBytes("UTF-8")));
        if (!actual.equals("ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"))
            throw new AssertionError(actual);
        return System.getProperty("java.vm.name") + "  /  Java " + Runtime.version().feature();
    }
}
