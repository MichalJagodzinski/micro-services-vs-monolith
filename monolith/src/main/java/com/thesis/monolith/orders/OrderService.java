package com.thesis.monolith.orders;

import com.thesis.monolith.documents.DocumentService;
import com.thesis.monolith.notifications.NotificationService;
import com.thesis.monolith.payments.PaymentResult;
import com.thesis.monolith.payments.PaymentService;
import io.micrometer.core.instrument.Counter;
import io.micrometer.core.instrument.MeterRegistry;
import io.micrometer.core.instrument.Timer;
import lombok.RequiredArgsConstructor;
import lombok.extern.slf4j.Slf4j;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;

import java.math.BigDecimal;
import java.util.List;
import java.util.UUID;

@Service
@RequiredArgsConstructor
@Slf4j
public class OrderService {

    private final OrderRepository orderRepository;
    private final PaymentService paymentService;
    private final DocumentService documentService;
    private final NotificationService notificationService;
    private final MeterRegistry meterRegistry;

    private Counter ordersCreated;
    private Counter ordersPaid;
    private Counter ordersFailed;
    private Timer orderProcessingTimer;

    @jakarta.annotation.PostConstruct
    void init() {
        ordersCreated = Counter.builder("orders.created").register(meterRegistry);
        ordersPaid = Counter.builder("orders.paid").register(meterRegistry);
        ordersFailed = Counter.builder("orders.failed").register(meterRegistry);
        orderProcessingTimer = Timer.builder("orders.processing.duration")
            .publishPercentiles(0.5, 0.95, 0.99)
            .register(meterRegistry);
    }

    @Transactional
    public OrderDtos.OrderResponse createOrder(OrderDtos.CreateOrderRequest req) {
        return orderProcessingTimer.record(() -> doCreate(req));
    }

    private OrderDtos.OrderResponse doCreate(OrderDtos.CreateOrderRequest req) {
        BigDecimal total = req.getUnitPrice().multiply(BigDecimal.valueOf(req.getQuantity()));

        Order order = Order.builder()
            .customerId(req.getCustomerId())
            .productId(req.getProductId())
            .quantity(req.getQuantity())
            .totalAmount(total)
            .status(OrderStatus.PENDING)
            .build();

        order = orderRepository.save(order);
        ordersCreated.increment();
        log.info("Order created: id={} customer={} amount={}", order.getId(), order.getCustomerId(), total);

        // Synchronous payment call (in-process)
        PaymentResult result = paymentService.authorize(order.getId(), order.getCustomerId(), total);

        if (result.isApproved()) {
            order.markAsPaid();
            orderRepository.save(order);
            ordersPaid.increment();

            // Generate document
            documentService.generateInvoice(order.getId(), order.getCustomerId(), total);

            // Send notification
            notificationService.sendOrderConfirmation(order.getCustomerId(), order.getId(), total);

            log.info("Order completed: id={}", order.getId());
        } else {
            order.markAsFailed();
            orderRepository.save(order);
            ordersFailed.increment();
            log.warn("Order failed payment: id={} reason={}", order.getId(), result.getReason());
        }

        return OrderDtos.OrderResponse.from(order);
    }

    @Transactional(readOnly = true)
    public OrderDtos.OrderResponse getOrder(UUID id) {
        Order o = orderRepository.findById(id)
            .orElseThrow(() -> new RuntimeException("Order not found: " + id));
        return OrderDtos.OrderResponse.from(o);
    }

    @Transactional(readOnly = true)
    public List<OrderDtos.OrderResponse> findByCustomer(String customerId) {
        return orderRepository.findByCustomerId(customerId).stream()
            .map(OrderDtos.OrderResponse::from)
            .toList();
    }
}
