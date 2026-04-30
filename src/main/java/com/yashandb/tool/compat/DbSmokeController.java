package com.yashandb.tool.compat;

import com.alibaba.druid.DbType;
import com.alibaba.druid.wall.WallSQLException;
import com.alibaba.druid.util.JdbcUtils;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.web.bind.annotation.DeleteMapping;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.PutMapping;
import org.springframework.web.bind.annotation.RequestParam;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RestController;

import javax.sql.DataSource;
import java.io.Reader;
import java.sql.Connection;
import java.sql.DatabaseMetaData;
import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.sql.ResultSetMetaData;
import java.sql.Statement;
import java.sql.SQLException;
import java.sql.Clob;
import java.sql.Blob;
import java.sql.Timestamp;
import java.time.Instant;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

@RestController
@RequestMapping("/api")
public class DbSmokeController {
    private final DataSource dataSource;
    private static final int MAX_FIRST_COLUMN_TEXT = 256;

    private static final String TYPES_TABLE = "DRUID_COMPAT_TYPES";

    @Value("${spring.datasource.url}")
    private String jdbcUrl;

    @Value("${spring.datasource.driver-class-name:}")
    private String driverClassName;

    public DbSmokeController(DataSource dataSource) {
        this.dataSource = dataSource;
    }

    @GetMapping("/ping")
    public Map<String, Object> ping() {
        Map<String, Object> out = new LinkedHashMap<>();
        out.put("ok", true);
        return out;
    }

    @GetMapping("/db/meta")
    public Map<String, Object> dbMeta() throws Exception {
        try (Connection conn = dataSource.getConnection()) {
            DatabaseMetaData md = conn.getMetaData();
            Map<String, Object> out = new LinkedHashMap<>();
            out.put("url", md.getURL());
            out.put("userName", md.getUserName());
            out.put("databaseProductName", md.getDatabaseProductName());
            out.put("databaseProductVersion", md.getDatabaseProductVersion());
            out.put("driverName", md.getDriverName());
            out.put("driverVersion", md.getDriverVersion());
            return out;
        }
    }

    @GetMapping("/db/select1")
    public Map<String, Object> select1() throws Exception {
        try (Connection conn = dataSource.getConnection();
             PreparedStatement ps = conn.prepareStatement("select 1 from dual");
             ResultSet rs = ps.executeQuery()) {
            rs.next();
            Map<String, Object> out = new LinkedHashMap<>();
            out.put("value", rs.getObject(1));
            return out;
        }
    }

    /**
     * 连接池/韧性测试辅助接口：占用一个连接一段时间，模拟长请求/慢 IO。
     * 用途：
     * - 连接池耗尽（maxActive 打满 + maxWait 超时）
     * - 并发/恢复场景下观察等待、超时、恢复行为
     */
    @GetMapping("/db/hold")
    public Map<String, Object> holdConnection(@RequestParam(value = "ms", defaultValue = "10000") long ms,
                                              @RequestParam(value = "query", defaultValue = "select 1 from dual") String query)
            throws Exception {
        if (ms < 0 || ms > 120_000) {
            throw new IllegalArgumentException("ms must be in [0,120000]");
        }
        long start = System.currentTimeMillis();
        boolean queryOk = false;
        try (Connection conn = dataSource.getConnection();
             PreparedStatement ps = conn.prepareStatement(query)) {
            try (ResultSet rs = ps.executeQuery()) {
                if (rs.next()) {
                    queryOk = true;
                }
            }
            if (ms > 0) {
                Thread.sleep(ms);
            }
        }
        long end = System.currentTimeMillis();
        Map<String, Object> out = new LinkedHashMap<>();
        out.put("ok", true);
        out.put("queryOk", queryOk);
        out.put("ms", ms);
        out.put("startedAt", Instant.ofEpochMilli(start).toString());
        out.put("finishedAt", Instant.ofEpochMilli(end).toString());
        out.put("elapsedMs", end - start);
        return out;
    }

    @PostMapping("/db/init")
    public Map<String, Object> initTable() throws Exception {
        String ddlMain = "CREATE TABLE DRUID_COMPAT_TEST (ID NUMBER PRIMARY KEY, NAME VARCHAR2(100))";
        try (Connection conn = dataSource.getConnection();
             PreparedStatement ps = conn.prepareStatement(ddlMain)) {
            ps.execute();
        } catch (SQLException ex) {
            // Keep init idempotent for manual repeated tests.
        }
        String ddlRef = "CREATE TABLE DRUID_COMPAT_REF (REF_ID NUMBER PRIMARY KEY, TEST_ID NUMBER, NOTE VARCHAR2(200))";
        try (Connection conn = dataSource.getConnection();
             PreparedStatement ps = conn.prepareStatement(ddlRef)) {
            ps.execute();
        } catch (SQLException ex) {
            // idempotent
        }

        Map<String, Object> out = new LinkedHashMap<>();
        out.put("ok", true);
        out.put("table", "DRUID_COMPAT_TEST");
        out.put("refTable", "DRUID_COMPAT_REF");
        return out;
    }

    /**
     * 数据类型覆盖表：用于 DML/复杂查询覆盖（insert/update/delete/select）。
     * 说明：表结构选择一组常见且对兼容性敏感的数据类型；避免过度依赖特定业务表。
     */
    @PostMapping("/db/types/init")
    public Map<String, Object> initTypesTable() throws Exception {
        String ddl = "CREATE TABLE " + TYPES_TABLE + " ("
                + "ID NUMBER PRIMARY KEY, "
                + "C_INT NUMBER(10), "
                + "C_DEC NUMBER(20,6), "
                + "C_VC VARCHAR2(100), "
                + "C_NVC NVARCHAR2(100), "
                + "C_CHAR CHAR(10), "
                + "C_DATE DATE, "
                + "C_TS TIMESTAMP, "
                + "C_CLOB CLOB, "
                + "C_BLOB BLOB, "
                + "C_RAW RAW(16), "
                + "C_NULLABLE VARCHAR2(20)"
                + ")";
        try (Connection conn = dataSource.getConnection();
             PreparedStatement ps = conn.prepareStatement(ddl)) {
            ps.execute();
        } catch (SQLException ex) {
            // idempotent
        }

        // indexes for common predicates/sort
        try (Connection conn = dataSource.getConnection();
             PreparedStatement ps = conn.prepareStatement("CREATE INDEX IDX_COMPAT_TYPES_INT ON " + TYPES_TABLE + "(C_INT)")) {
            ps.execute();
        } catch (SQLException ex) {
            // idempotent
        }
        try (Connection conn = dataSource.getConnection();
             PreparedStatement ps = conn.prepareStatement("CREATE INDEX IDX_COMPAT_TYPES_DATE ON " + TYPES_TABLE + "(C_DATE)")) {
            ps.execute();
        } catch (SQLException ex) {
            // idempotent
        }

        Map<String, Object> out = new LinkedHashMap<>();
        out.put("ok", true);
        out.put("table", TYPES_TABLE);
        return out;
    }

    /**
     * 造数：覆盖常见类型取值与 NULL。
     */
    @PostMapping("/db/types/seed")
    public Map<String, Object> seedTypes(@RequestParam("startId") long startId,
                                         @RequestParam("count") int count) throws Exception {
        if (count < 1 || count > 200) {
            throw new IllegalArgumentException("count must be in [1,200]");
        }

        String sql = "INSERT INTO " + TYPES_TABLE + "("
                + "ID,C_INT,C_DEC,C_VC,C_NVC,C_CHAR,C_DATE,C_TS,C_CLOB,C_BLOB,C_RAW,C_NULLABLE"
                + ") VALUES(?,?,?,?,?,?,?,?,?,?,?,?)";

        int total = 0;
        try (Connection conn = dataSource.getConnection();
             PreparedStatement ps = conn.prepareStatement(sql)) {
            for (int i = 0; i < count; i++) {
                long id = startId + i;
                int vInt = (int) (id % 17);
                double vDec = (id % 1000) / 3.0;
                String vc = "txt_" + id;
                String nvc = "n_" + id;
                String ch = String.format("C%08d", (int) (id % 100000000));
                java.sql.Date d = new java.sql.Date(System.currentTimeMillis() - (id % 30) * 86400000L);
                Timestamp ts = new Timestamp(System.currentTimeMillis() - (id % 3600) * 1000L);
                String clob = "clob_" + id + "_abcdefghijklmnopqrstuvwxyz_0123456789";
                byte[] blob = new byte[]{(byte) (id & 0xFF), 0x01, 0x02, 0x03, 0x04};
                byte[] raw = new byte[]{
                        (byte) (id & 0xFF), (byte) ((id >> 8) & 0xFF), 0x11, 0x22,
                        0x33, 0x44, 0x55, 0x66,
                        0x77, (byte) 0x88, (byte) 0x99, (byte) 0xAA,
                        (byte) 0xBB, (byte) 0xCC, (byte) 0xDD, (byte) 0xEE
                };

                ps.setLong(1, id);
                ps.setInt(2, vInt);
                ps.setDouble(3, vDec);
                ps.setString(4, vc);
                ps.setString(5, nvc);
                ps.setString(6, ch);
                ps.setDate(7, d);
                ps.setTimestamp(8, ts);
                ps.setString(9, clob);
                ps.setBytes(10, blob);
                ps.setBytes(11, raw);
                if (i % 5 == 0) {
                    ps.setNull(12, java.sql.Types.VARCHAR);
                } else {
                    ps.setString(12, "n_" + (i % 3));
                }
                total += ps.executeUpdate();
            }
        }

        Map<String, Object> out = new LinkedHashMap<>();
        out.put("rows", total);
        out.put("table", TYPES_TABLE);
        return out;
    }

    @PutMapping("/db/types/updateById")
    public Map<String, Object> updateTypesById(@RequestParam("id") long id,
                                               @RequestParam(value = "newText", defaultValue = "updated") String newText) throws Exception {
        String sql = "UPDATE " + TYPES_TABLE + " SET C_VC=?, C_DEC=C_DEC+1, C_NULLABLE=? WHERE ID=?";
        int rows;
        try (Connection conn = dataSource.getConnection();
             PreparedStatement ps = conn.prepareStatement(sql)) {
            ps.setString(1, newText + "_" + id);
            ps.setString(2, "u_" + (id % 10));
            ps.setLong(3, id);
            rows = ps.executeUpdate();
        }
        Map<String, Object> out = new LinkedHashMap<>();
        out.put("rows", rows);
        return out;
    }

    @DeleteMapping("/db/types/deleteByIntRange")
    public Map<String, Object> deleteByIntRange(@RequestParam("min") int min,
                                                @RequestParam("max") int max) throws Exception {
        String sql = "DELETE FROM " + TYPES_TABLE + " WHERE C_INT BETWEEN ? AND ?";
        int rows;
        try (Connection conn = dataSource.getConnection();
             PreparedStatement ps = conn.prepareStatement(sql)) {
            ps.setInt(1, min);
            ps.setInt(2, max);
            rows = ps.executeUpdate();
        }
        Map<String, Object> out = new LinkedHashMap<>();
        out.put("rows", rows);
        return out;
    }

    @DeleteMapping("/db/types/deleteByVarcharPrefix")
    public Map<String, Object> deleteByVarcharPrefix(@RequestParam("prefix") String prefix) throws Exception {
        String sql = "DELETE FROM " + TYPES_TABLE + " WHERE C_VC LIKE ?";
        int rows;
        try (Connection conn = dataSource.getConnection();
             PreparedStatement ps = conn.prepareStatement(sql)) {
            ps.setString(1, prefix + "%");
            rows = ps.executeUpdate();
        }
        Map<String, Object> out = new LinkedHashMap<>();
        out.put("rows", rows);
        return out;
    }

    @DeleteMapping("/db/types/deleteByDateBefore")
    public Map<String, Object> deleteByDateBefore(@RequestParam("yyyyMMdd") String yyyyMMdd) throws Exception {
        // Use TO_DATE for strict parsing; this is a compatibility test (Oracle dbType path)
        String sql = "DELETE FROM " + TYPES_TABLE + " WHERE C_DATE < TO_DATE(?, 'YYYY-MM-DD')";
        int rows;
        try (Connection conn = dataSource.getConnection();
             PreparedStatement ps = conn.prepareStatement(sql)) {
            ps.setString(1, yyyyMMdd);
            rows = ps.executeUpdate();
        }
        Map<String, Object> out = new LinkedHashMap<>();
        out.put("rows", rows);
        return out;
    }

    @DeleteMapping("/db/types/deleteByTimestampBefore")
    public Map<String, Object> deleteByTimestampBefore(@RequestParam("epochMs") long epochMs) throws Exception {
        String sql = "DELETE FROM " + TYPES_TABLE + " WHERE C_TS < ?";
        int rows;
        try (Connection conn = dataSource.getConnection();
             PreparedStatement ps = conn.prepareStatement(sql)) {
            ps.setTimestamp(1, new Timestamp(epochMs));
            rows = ps.executeUpdate();
        }
        Map<String, Object> out = new LinkedHashMap<>();
        out.put("rows", rows);
        return out;
    }

    @GetMapping("/db/types/list")
    public List<Map<String, Object>> typesList(@RequestParam(value = "limit", defaultValue = "50") int limit) throws Exception {
        if (limit < 1 || limit > 200) {
            throw new IllegalArgumentException("limit must be in [1,200]");
        }
        String sql = "SELECT ID, C_INT, C_DEC, C_VC, C_NVC, C_CHAR, C_DATE, C_TS, C_CLOB, C_BLOB, C_RAW, C_NULLABLE "
                + "FROM " + TYPES_TABLE + " ORDER BY ID";
        return queryToList(sql, limit);
    }

    /**
     * 复杂查询：覆盖子查询、聚合、CASE、NULL、排序与“类分页”（ROWNUM）。
     */
    @GetMapping("/db/types/selectComplex")
    public List<Map<String, Object>> typesSelectComplex(
            @RequestParam(value = "minInt", defaultValue = "3") int minInt,
            @RequestParam(value = "prefix", defaultValue = "txt_") String prefix,
            @RequestParam(value = "limit", defaultValue = "50") int limit) throws Exception {
        if (limit < 1 || limit > 200) {
            throw new IllegalArgumentException("limit must be in [1,200]");
        }

        String inner = "SELECT "
                + "t.ID AS ID, "
                + "t.C_INT AS C_INT, "
                + "t.C_DEC AS C_DEC, "
                + "t.C_VC AS C_VC, "
                + "t.C_DATE AS C_DATE, "
                + "t.C_TS AS C_TS, "
                + "CASE WHEN t.C_INT >= ? THEN 'GE' ELSE 'LT' END AS INT_BUCKET, "
                + "(SELECT COUNT(*) FROM " + TYPES_TABLE + " x WHERE x.C_INT = t.C_INT) AS SAME_INT_CNT, "
                + "LENGTH(t.C_CLOB) AS CLOB_LEN, "
                + "t.C_NULLABLE AS C_NULLABLE "
                + "FROM " + TYPES_TABLE + " t "
                + "WHERE (t.C_INT >= ? OR t.C_VC LIKE ?) "
                + "ORDER BY t.C_INT DESC, t.ID ASC";
        String sql = "SELECT * FROM (" + inner + ") WHERE ROWNUM <= ?";

        List<Map<String, Object>> result = new ArrayList<>();
        try (Connection conn = dataSource.getConnection();
             PreparedStatement ps = conn.prepareStatement(sql)) {
            ps.setInt(1, minInt);
            ps.setInt(2, minInt);
            ps.setString(3, prefix + "%");
            ps.setInt(4, limit);
            try (ResultSet rs = ps.executeQuery()) {
                result = resultSetToList(rs, limit);
            }
        }
        return result;
    }

    private List<Map<String, Object>> queryToList(String sql, int limit) throws Exception {
        List<Map<String, Object>> result = new ArrayList<>();
        try (Connection conn = dataSource.getConnection();
             PreparedStatement ps = conn.prepareStatement(sql);
             ResultSet rs = ps.executeQuery()) {
            result = resultSetToList(rs, limit);
        }
        return result;
    }

    private List<Map<String, Object>> resultSetToList(ResultSet rs, int limit) throws Exception {
        List<Map<String, Object>> result = new ArrayList<>();
        ResultSetMetaData md = rs.getMetaData();
        int cols = md.getColumnCount();
        int n = 0;
        while (rs.next()) {
            Map<String, Object> row = new LinkedHashMap<>();
            for (int i = 1; i <= cols; i++) {
                String label = md.getColumnLabel(i);
                if (label == null || label.isEmpty()) {
                    label = md.getColumnName(i);
                }
                Object v = rs.getObject(i);
                row.put(label.toLowerCase(), sanitizeJdbcValue(v));
            }
            result.add(row);
            n++;
            if (n >= limit) {
                break;
            }
        }
        return result;
    }

    /**
     * 扩展场景：仅建从表（与 {@link #initTable} 中幂等 DDL 相同）。便于文档与旧脚本兼容；
     * 自动化 v4 仅依赖 {@code POST /api/db/init} 即可创建两张表。
     */
    @PostMapping("/db/initAdvanced")
    public Map<String, Object> initAdvanced() throws Exception {
        String ddl = "CREATE TABLE DRUID_COMPAT_REF (REF_ID NUMBER PRIMARY KEY, TEST_ID NUMBER, NOTE VARCHAR2(200))";
        try (Connection conn = dataSource.getConnection();
             PreparedStatement ps = conn.prepareStatement(ddl)) {
            ps.execute();
        } catch (SQLException ex) {
            // idempotent
        }
        Map<String, Object> out = new LinkedHashMap<>();
        out.put("ok", true);
        out.put("table", "DRUID_COMPAT_REF");
        return out;
    }

    @PostMapping("/db/ref/insert")
    public Map<String, Object> refInsert(@RequestParam("refId") long refId,
                                         @RequestParam("testId") long testId,
                                         @RequestParam("note") String note) throws Exception {
        String sql = "INSERT INTO DRUID_COMPAT_REF(REF_ID, TEST_ID, NOTE) VALUES(?, ?, ?)";
        int rows;
        try (Connection conn = dataSource.getConnection();
             PreparedStatement ps = conn.prepareStatement(sql)) {
            ps.setLong(1, refId);
            ps.setLong(2, testId);
            ps.setString(3, note);
            rows = ps.executeUpdate();
        }
        Map<String, Object> out = new LinkedHashMap<>();
        out.put("rows", rows);
        return out;
    }

    @DeleteMapping("/db/ref/deleteByTestId")
    public Map<String, Object> refDeleteByTestId(@RequestParam("testId") long testId) throws Exception {
        String sql = "DELETE FROM DRUID_COMPAT_REF WHERE TEST_ID=?";
        int rows;
        try (Connection conn = dataSource.getConnection();
             PreparedStatement ps = conn.prepareStatement(sql)) {
            ps.setLong(1, testId);
            rows = ps.executeUpdate();
        }
        Map<String, Object> out = new LinkedHashMap<>();
        out.put("rows", rows);
        return out;
    }

    @GetMapping("/db/joinList")
    public List<Map<String, Object>> joinList() throws Exception {
        String sql = "SELECT t.ID AS ID, t.NAME AS NAME, r.NOTE AS NOTE "
                + "FROM DRUID_COMPAT_TEST t "
                + "LEFT JOIN DRUID_COMPAT_REF r ON t.ID = r.TEST_ID "
                + "ORDER BY t.ID";
        List<Map<String, Object>> result = new ArrayList<>();
        try (Connection conn = dataSource.getConnection();
             PreparedStatement ps = conn.prepareStatement(sql);
             ResultSet rs = ps.executeQuery()) {
            while (rs.next()) {
                Map<String, Object> row = new LinkedHashMap<>();
                row.put("id", rs.getLong("ID"));
                row.put("name", rs.getString("NAME"));
                row.put("note", rs.getString("NOTE"));
                result.add(row);
            }
        }
        return result;
    }

    /**
     * 批量插入主表：用于产生多条不同 SQL 指纹（Stat 聚合更真实）。
     */
    @PostMapping("/db/batchInsert")
    public Map<String, Object> batchInsert(@RequestParam("startId") long startId,
                                           @RequestParam("count") int count,
                                           @RequestParam(value = "namePrefix", defaultValue = "batch_") String namePrefix)
            throws Exception {
        if (count < 1 || count > 500) {
            throw new IllegalArgumentException("count must be in [1,500]");
        }
        String sql = "INSERT INTO DRUID_COMPAT_TEST(ID, NAME) VALUES(?, ?)";
        int total = 0;
        try (Connection conn = dataSource.getConnection();
             PreparedStatement ps = conn.prepareStatement(sql)) {
            for (int i = 0; i < count; i++) {
                long id = startId + i;
                ps.setLong(1, id);
                ps.setString(2, namePrefix + id);
                total += ps.executeUpdate();
            }
        }
        Map<String, Object> out = new LinkedHashMap<>();
        out.put("rows", total);
        return out;
    }

    @PostMapping("/db/insert")
    public Map<String, Object> insert(@RequestParam("id") long id,
                                      @RequestParam("name") String name) throws Exception {
        String sql = "INSERT INTO DRUID_COMPAT_TEST(ID, NAME) VALUES(?, ?)";
        int rows;
        try (Connection conn = dataSource.getConnection();
             PreparedStatement ps = conn.prepareStatement(sql)) {
            ps.setLong(1, id);
            ps.setString(2, name);
            rows = ps.executeUpdate();
        }
        Map<String, Object> out = new LinkedHashMap<>();
        out.put("rows", rows);
        return out;
    }

    @PutMapping("/db/update")
    public Map<String, Object> update(@RequestParam("id") long id,
                                      @RequestParam("name") String name) throws Exception {
        String sql = "UPDATE DRUID_COMPAT_TEST SET NAME=? WHERE ID=?";
        int rows;
        try (Connection conn = dataSource.getConnection();
             PreparedStatement ps = conn.prepareStatement(sql)) {
            ps.setString(1, name);
            ps.setLong(2, id);
            rows = ps.executeUpdate();
        }
        Map<String, Object> out = new LinkedHashMap<>();
        out.put("rows", rows);
        return out;
    }

    @DeleteMapping("/db/delete")
    public Map<String, Object> delete(@RequestParam("id") long id) throws Exception {
        String sql = "DELETE FROM DRUID_COMPAT_TEST WHERE ID=?";
        int rows;
        try (Connection conn = dataSource.getConnection();
             PreparedStatement ps = conn.prepareStatement(sql)) {
            ps.setLong(1, id);
            rows = ps.executeUpdate();
        }
        Map<String, Object> out = new LinkedHashMap<>();
        out.put("rows", rows);
        return out;
    }

    @GetMapping("/db/list")
    public List<Map<String, Object>> list() throws Exception {
        String sql = "SELECT ID, NAME FROM DRUID_COMPAT_TEST ORDER BY ID";
        List<Map<String, Object>> result = new ArrayList<>();
        try (Connection conn = dataSource.getConnection();
             PreparedStatement ps = conn.prepareStatement(sql);
             ResultSet rs = ps.executeQuery()) {
            while (rs.next()) {
                Map<String, Object> row = new LinkedHashMap<>();
                row.put("id", rs.getLong("ID"));
                row.put("name", rs.getString("NAME"));
                result.add(row);
            }
        }
        return result;
    }

    @GetMapping("/druid/infer")
    public Map<String, Object> druidInfer() throws Exception {
        Map<String, Object> out = new LinkedHashMap<>();
        out.put("spring.datasource.url", jdbcUrl);
        out.put("spring.datasource.driver-class-name", driverClassName);
        out.put("JdbcUtils.getDriverClassName(url)", JdbcUtils.getDriverClassName(jdbcUrl));
        out.put("JdbcUtils.getDbType(url,null)", JdbcUtils.getDbType(jdbcUrl, null));
        out.put("DbType.of(dbType)", DbType.of(JdbcUtils.getDbType(jdbcUrl, null)));
        out.put("expectedDbTypeForYasdb", DbType.oracle);
        return out;
    }

    /**
     * 用于 Wall/异常路径的全自动验证入口：
     * - 使用 Statement.execute(sql) 执行原始 SQL（相对 PreparedStatement 更容易触发 Wall 规则）
     * - 返回 whether Wall 拦截、异常类型等机器可判定字段
     */
    @PostMapping("/db/sql/execute")
    public Map<String, Object> sqlExecute(@RequestParam("sql") String sql) {
        Map<String, Object> out = new LinkedHashMap<>();
        out.put("sql", sql);

        boolean success = false;
        boolean wallBlocked = false;
        Object firstColumnValue = null;
        Integer updateCount = null;
        String exceptionClass = null;
        String exceptionMessage = null;

        try (Connection conn = dataSource.getConnection();
             Statement stmt = conn.createStatement()) {
            boolean hasResultSet = stmt.execute(sql);

            if (hasResultSet) {
                try (ResultSet rs = stmt.getResultSet()) {
                    if (rs != null && rs.next()) {
                        Object v = rs.getObject(1);
                        firstColumnValue = sanitizeJdbcValue(v);
                    }
                }
            } else {
                int uc = stmt.getUpdateCount();
                if (uc >= 0) {
                    updateCount = uc;
                }
            }

            success = true;
        } catch (SQLException ex) {
            exceptionClass = ex.getClass().getName();
            exceptionMessage = ex.getMessage();
            wallBlocked = ex instanceof WallSQLException;
            // 兼容：Wall 可能被 Druid 包装为普通 SQLException，这里基于异常信息做二次判定
            if (!wallBlocked && exceptionMessage != null) {
                String msg = exceptionMessage.toLowerCase();
                wallBlocked = msg.contains("sql injection violation")
                        || msg.contains("drop table not allow")
                        || msg.contains("not allow");
            }
        }

        out.put("success", success);
        out.put("wallBlocked", wallBlocked);
        out.put("firstColumnValue", firstColumnValue);
        out.put("updateCount", updateCount);
        out.put("exceptionClass", exceptionClass);
        out.put("exceptionMessage", exceptionMessage);
        return out;
    }

    private static Object sanitizeJdbcValue(Object v) {
        if (v == null) {
            return null;
        }
        if (v instanceof CharSequence || v instanceof Number || v instanceof Boolean) {
            return v;
        }
        if (v instanceof Clob) {
            try {
                String s = readClobPreview((Clob) v, MAX_FIRST_COLUMN_TEXT);
                Map<String, Object> out = new LinkedHashMap<>();
                out.put("type", "CLOB");
                out.put("length", safeClobLength((Clob) v));
                out.put("preview", s);
                return out;
            } catch (Exception ex) {
                Map<String, Object> out = new LinkedHashMap<>();
                out.put("type", "CLOB");
                out.put("error", ex.getClass().getName() + ": " + ex.getMessage());
                return out;
            }
        }
        if (v instanceof Blob) {
            try {
                Map<String, Object> out = new LinkedHashMap<>();
                out.put("type", "BLOB");
                out.put("length", ((Blob) v).length());
                return out;
            } catch (Exception ex) {
                Map<String, Object> out = new LinkedHashMap<>();
                out.put("type", "BLOB");
                out.put("error", ex.getClass().getName() + ": " + ex.getMessage());
                return out;
            }
        }
        if (v instanceof java.util.Date) {
            return v.toString();
        }
        // Fallback: never return driver-specific objects (Reader/InputStream/etc.) to JSON
        String s = String.valueOf(v);
        if (s.length() > MAX_FIRST_COLUMN_TEXT) {
            s = s.substring(0, MAX_FIRST_COLUMN_TEXT);
        }
        Map<String, Object> out = new LinkedHashMap<>();
        out.put("type", v.getClass().getName());
        out.put("preview", s);
        return out;
    }

    private static Long safeClobLength(Clob clob) {
        try {
            return clob.length();
        } catch (Exception ex) {
            return null;
        }
    }

    private static String readClobPreview(Clob clob, int maxChars) throws Exception {
        try (Reader r = clob.getCharacterStream()) {
            if (r == null) {
                return null;
            }
            char[] buf = new char[Math.min(1024, Math.max(1, maxChars))];
            StringBuilder sb = new StringBuilder();
            while (sb.length() < maxChars) {
                int need = Math.min(buf.length, maxChars - sb.length());
                int n = r.read(buf, 0, need);
                if (n < 0) {
                    break;
                }
                sb.append(buf, 0, n);
            }
            return sb.toString();
        }
    }

    /**
     * 事务用例：insert 后 rollback，并通过 list 验证数据不会落库。
     */
    @PostMapping("/db/txn/insertRollback")
    public Map<String, Object> insertRollback(@RequestParam("id") long id,
                                                 @RequestParam("name") String name) throws Exception {
        String insertSql = "INSERT INTO DRUID_COMPAT_TEST(ID, NAME) VALUES(?, ?)";
        String selectSql = "SELECT ID, NAME FROM DRUID_COMPAT_TEST WHERE ID=?";

        boolean inserted = false;
        boolean existsAfterRollback = false;

        try (Connection conn = dataSource.getConnection()) {
            conn.setAutoCommit(false);
            try (PreparedStatement ps = conn.prepareStatement(insertSql)) {
                ps.setLong(1, id);
                ps.setString(2, name);
                inserted = ps.executeUpdate() == 1;
            }
            conn.rollback();

            // 验证 rollback 后记录不可见
            try (PreparedStatement ps = conn.prepareStatement(selectSql)) {
                ps.setLong(1, id);
                try (ResultSet rs = ps.executeQuery()) {
                    if (rs.next()) {
                        existsAfterRollback = true;
                    }
                }
            }
        }

        Map<String, Object> out = new LinkedHashMap<>();
        out.put("inserted", inserted);
        out.put("existsAfterRollback", existsAfterRollback);
        return out;
    }
}

