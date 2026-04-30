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
import java.sql.Connection;
import java.sql.DatabaseMetaData;
import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.sql.Statement;
import java.sql.SQLException;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

@RestController
@RequestMapping("/api")
public class DbSmokeController {
    private final DataSource dataSource;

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

    @PostMapping("/db/init")
    public Map<String, Object> initTable() throws Exception {
        String ddl = "CREATE TABLE DRUID_COMPAT_TEST (ID NUMBER PRIMARY KEY, NAME VARCHAR2(100))";
        try (Connection conn = dataSource.getConnection();
             PreparedStatement ps = conn.prepareStatement(ddl)) {
            ps.execute();
        } catch (SQLException ex) {
            // Keep init idempotent for manual repeated tests.
        }

        Map<String, Object> out = new LinkedHashMap<>();
        out.put("ok", true);
        out.put("table", "DRUID_COMPAT_TEST");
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
                        firstColumnValue = rs.getObject(1);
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

