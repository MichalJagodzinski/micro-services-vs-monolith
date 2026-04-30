package com.thesis.documentservice;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import io.micrometer.core.instrument.Counter;
import io.micrometer.core.instrument.MeterRegistry;
import io.micrometer.core.instrument.Timer;
import jakarta.persistence.*;
import lombok.*;
import org.springframework.boot.SpringApplication;
import org.springframework.boot.autoconfigure.SpringBootApplication;
import org.springframework.data.jpa.repository.JpaRepository;
import org.springframework.kafka.annotation.EnableKafka;
import org.springframework.kafka.annotation.KafkaListener;
import org.springframework.kafka.core.KafkaTemplate;
import org.springframework.transaction.annotation.Transactional;
import org.springframework.web.bind.annotation.*;

import java.math.BigDecimal;
import java.time.Instant;
import java.util.Map;
import java.util.Optional;
import java.util.UUID;

@SpringBootApplication
@EnableKafka
public class DocumentServiceApplication {
    public static void main(String[] args) {
        SpringApplication.run(DocumentServiceApplication.class, args);
    }
}

@Entity
@Table(name = "documents")
@Data
@NoArgsConstructor
@AllArgsConstructor
@Builder
class Document {
    @Id
    @GeneratedValue(strategy = GenerationType.UUID)
    private UUID id;

    @Column(nullable = false)
    private UUID orderId;

    @Column(nullable = false)
    private String customerId;

    @Column(nullable = false, length = 30)
    private String documentType;

    @Column(precision = 12, scale = 2)
    private BigDecimal amount;

    @Column(nullable = false)
    private Integer sizeBytes;

    @Column(nullable = false)
    private Instant createdAt;

    @PrePersist
    void onCreate() { if (createdAt == null) createdAt = Instant.now(); }
}

interface DocumentRepository extends JpaRepository<Document, UUID> {
    Optional<Document> findByOrderId(UUID orderId);
}

@org.springframework.stereotype.Service
@RequiredArgsConstructor
@lombok.extern.slf4j.Slf4j
class DocumentDomainService {

    private final DocumentRepository documentRepository;
    private final KafkaTemplate<String, String> kafka;
    private final MeterRegistry meterRegistry;
    private final ObjectMapper mapper = new ObjectMapper();

    private Timer generateTimer;
    private Counter generated;

    @jakarta.annotation.PostConstruct
    void init() {
        generateTimer = Timer.builder("document.generation.duration")
            .publishPercentiles(0.5, 0.95, 0.99).register(meterRegistry);
        generated = Counter.builder("document.generated").register(meterRegistry);
    }

    @Transactional
    public Document generate(UUID orderId, String customerId, BigDecimal amount) {
        Document doc = generateTimer.record(() -> {
            byte[] payload = simulatePdfBuild();
            Document d = Document.builder()
                .orderId(orderId).customerId(customerId)
                .documentType("INVOICE").amount(amount)
                .sizeBytes(payload.length).build();
            return documentRepository.save(d);
        });
        generated.increment();
        publishEvent("documents", doc.getId().toString(), Map.of(
            "type", "DocumentGenerated",
            "documentId", doc.getId().toString(),
            "orderId", orderId.toString(),
            "customerId", customerId
        ));
        return doc;
    }

    private byte[] simulatePdfBuild() {
        byte[] buf = new byte[8192];
        int rounds = 5000 + (int)(Math.random() * 5000);
        long acc = 0;
        for (int i = 0; i < rounds; i++) {
            acc = acc * 31 + i;
            buf[i & 8191] = (byte)(acc & 0xFF);
        }
        return buf;
    }

    private void publishEvent(String topic, String key, Map<String, ?> payload) {
        try {
            kafka.send(topic, key, mapper.writeValueAsString(payload));
        } catch (Exception e) {
            log.error("Failed to publish event: {}", e.getMessage());
        }
    }
}

@org.springframework.stereotype.Component
@RequiredArgsConstructor
@lombok.extern.slf4j.Slf4j
class OrderEventListener {

    private final DocumentDomainService service;
    private final ObjectMapper mapper = new ObjectMapper();

    @KafkaListener(topics = "orders", groupId = "document-service")
    public void onOrderEvent(String message) {
        try {
            JsonNode node = mapper.readTree(message);
            String type = node.path("type").asText();
            if (!"OrderPaid".equals(type)) return;

            UUID orderId = UUID.fromString(node.path("orderId").asText());
            String customerId = node.path("customerId").asText();
            BigDecimal amount = node.path("amount").decimalValue();

            log.info("Generating invoice for order: {}", orderId);
            service.generate(orderId, customerId, amount);
        } catch (Exception e) {
            log.error("Failed to process order event: {}", e.getMessage());
        }
    }
}

@RestController
@RequestMapping("/api/documents")
@RequiredArgsConstructor
class DocumentController {

    private final DocumentRepository repository;

    @GetMapping("/{id}")
    public Map<String, Object> get(@PathVariable UUID id) {
        Document d = repository.findById(id).orElseThrow();
        return Map.of(
            "id", d.getId().toString(),
            "orderId", d.getOrderId().toString(),
            "type", d.getDocumentType(),
            "sizeBytes", d.getSizeBytes(),
            "createdAt", d.getCreatedAt().toString()
        );
    }

    @GetMapping("/by-order/{orderId}")
    public Map<String, Object> byOrder(@PathVariable UUID orderId) {
        Document d = repository.findByOrderId(orderId).orElseThrow();
        return Map.of(
            "id", d.getId().toString(),
            "orderId", d.getOrderId().toString(),
            "type", d.getDocumentType()
        );
    }
}

@RestController
class HealthController {
    @GetMapping("/")
    public Map<String, String> root() {
        return Map.of("service", "document-service", "status", "UP");
    }
}
